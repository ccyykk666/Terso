import SwiftUI
import UIKit

@MainActor
private func makePopUpButton(label: String, actions: [UIAction], maxWidth: CGFloat = 200) -> UIButton {
    var config = UIButton.Configuration.plain()
    config.titleLineBreakMode = .byTruncatingTail
    config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 0)
    let button = UIButton(configuration: config)
    button.accessibilityLabel = label
    button.showsMenuAsPrimaryAction = true
    button.changesSelectionAsPrimaryAction = true
    button.contentHorizontalAlignment = .trailing
    button.titleLabel?.numberOfLines = 1
    button.titleLabel?.lineBreakMode = .byTruncatingTail
    button.menu = UIMenu(options: .singleSelection, children: actions)

    let fitted = button.sizeThatFits(CGSize(width: maxWidth, height: 44))
    let width = min(maxWidth, max(fitted.width + 6, 48))
    button.frame = CGRect(x: 0, y: 0, width: width, height: 44)
    return button
}

@MainActor
private func makeUniformSettingsTile(
    assetName: String? = nil,
    systemName: String? = nil,
    glyphSize: CGFloat = 16,
    traits: UITraitCollection
) -> UIImage {
    let canvas = CGSize(width: 28, height: 28)
    let tileBg = UIColor.tertiarySystemFill.resolvedColor(with: traits)
    let tileBorder = UIColor.separator.withAlphaComponent(0.28).resolvedColor(with: traits)
    let glyphTint = UIColor.label.resolvedColor(with: traits)

    let renderer = UIGraphicsImageRenderer(size: canvas)
    let image = renderer.image { _ in
        let rect = CGRect(origin: .zero, size: canvas)
        let path = UIBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), cornerRadius: 7)
        tileBg.setFill()
        path.fill()
        tileBorder.setStroke()
        path.lineWidth = 0.5
        path.stroke()

        var glyph: UIImage?
        if let assetName, let loaded = UIImage(named: assetName) {
            glyph = loaded.withTintColor(glyphTint, renderingMode: .alwaysOriginal)
        } else if let systemName {
            let symCfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
            glyph = UIImage(systemName: systemName, withConfiguration: symCfg)?
                .withTintColor(glyphTint, renderingMode: .alwaysOriginal)
        }

        if let glyph {
            let maxDim = max(glyph.size.width, glyph.size.height)
            let scale = maxDim > 0 ? (glyphSize / maxDim) : 1
            let drawSize = CGSize(width: glyph.size.width * scale, height: glyph.size.height * scale)
            let drawRect = CGRect(
                x: (canvas.width - drawSize.width) / 2,
                y: (canvas.height - drawSize.height) / 2,
                width: drawSize.width,
                height: drawSize.height
            )
            glyph.draw(in: drawRect)
        }
    }
    return image.withRenderingMode(.alwaysOriginal)
}

@MainActor
private func makeAlignedSymbolIcon(systemName: String, fitSize: CGFloat = 18) -> UIImage? {
    let canvas = CGSize(width: 28, height: 28)
    let config = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
    guard let symbol = UIImage(systemName: systemName, withConfiguration: config) else { return nil }
    let maxDim = max(symbol.size.width, symbol.size.height)
    guard maxDim > 0 else { return nil }
    let scale = fitSize / maxDim
    let drawSize = CGSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
    let renderer = UIGraphicsImageRenderer(size: canvas)
    let drawn = renderer.image { _ in
        let rect = CGRect(
            x: (canvas.width - drawSize.width) / 2,
            y: (canvas.height - drawSize.height) / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        symbol.draw(in: rect)
    }
    return drawn.withRenderingMode(.alwaysTemplate)
}

@MainActor
private func applyLeadingIcon(
    _ config: inout UIListContentConfiguration,
    image: UIImage?,
    tintColor: UIColor,
    cell: UITableViewCell
) {
    config.image = image
    config.imageProperties.reservedLayoutSize = CGSize(width: 28, height: 28)
    config.imageProperties.maximumSize = CGSize(width: 28, height: 28)
    config.imageProperties.tintColor = tintColor
    config.imageToTextPadding = 12
    config.textProperties.numberOfLines = 1
    cell.separatorInset = UIEdgeInsets(top: 0, left: 56, bottom: 0, right: 0)
}

/// Native UIKit insetGrouped Settings screen with zero footers.
final class SettingsViewController: UITableViewController, UIAdaptivePresentationControllerDelegate {
    private enum Section: Int, CaseIterable {
        case aiAccounts = 0
        case engineRouting = 1
        case cameraAndRates = 2
        case system = 3
        case dataAndAbout = 4
        case credit = 5

        var title: String? {
            switch self {
            case .aiAccounts: "授权"
            case .engineRouting: "翻译引擎"
            case .cameraAndRates: "相机与汇率"
            case .system: "系统"
            case .dataAndAbout: "数据与关于"
            case .credit: nil
            }
        }
    }

    private enum AccountRow {
        case chatGPT
        case chatGPTReconsent
        case openRouter
        case manualAPIKeys
    }

    private enum EngineRow {
        case modelSelection
        case autoOrder
        case promptManagement
        case aiTimeout
        case appleIntelligence
        case usageNote
    }

    private let appState: AppState
    private let observer = StateObserver()
    private var didAutoPushAddModel = false

    private var appVersionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    private var accountRows: [AccountRow] {
        var rows: [AccountRow] = [.chatGPT]
        if appState.chatGPTState.isConnected && appState.chatGPTMissingPlanScope {
            rows.append(.chatGPTReconsent)
        }
        rows.append(.openRouter)
        rows.append(.manualAPIKeys)
        return rows
    }

    private var engineRows: [EngineRow] {
        [
            .modelSelection,
            .autoOrder,
            .promptManagement,
            .aiTimeout,
            .appleIntelligence,
            .usageNote,
        ]
    }

    init(appState: AppState) {
        self.appState = appState
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "设置"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "完成",
            style: .prominent,
            target: self,
            action: #selector(doneTapped)
        )

        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "DefaultCell")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "CreditCell")

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (vc: SettingsViewController, _) in
            vc.tableView.reloadData()
        }

        appState.refreshAppleIntelligenceAvailability()
        appState.reloadOAuthStates()
        if appState.chatGPTState.isConnected && appState.chatGPTAvailableModels.isEmpty {
            Task { await appState.refreshChatGPTModels() }
        }
        if appState.openRouterState.isConnected && appState.openRouterCatalog.isEmpty {
            Task { await appState.refreshOpenRouterModels() }
        }
        bindState()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if appState.shouldOpenAddModelInSettings, !didAutoPushAddModel {
            didAutoPushAddModel = true
            appState.shouldOpenAddModelInSettings = false
            pushManualModels(autoOpenAdd: true)
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        appState.isSettingsPresented = false
    }

    private func bindState() {
        observer.start { [weak self] in
            guard let self else { return }
            _ = self.appState.engineOrder
            _ = self.appState.customPrompts
            _ = self.appState.savedPromptPresets
            _ = self.appState.chatGPTState
            _ = self.appState.chatGPTMissingPlanScope
            _ = self.appState.chatGPTModelSlug
            _ = self.appState.chatGPTAvailableModels
            _ = self.appState.isRefreshingChatGPTModels
            _ = self.appState.chatGPTConnectionTest
            _ = self.appState.openRouterState
            _ = self.appState.openRouterTextModel
            _ = self.appState.openRouterVisionModel
            _ = self.appState.openRouterCatalog
            _ = self.appState.isRefreshingOpenRouterModels
            _ = self.appState.openRouterConnectionTest
            _ = self.appState.preferredAIChannel
            _ = self.appState.reasoningEffort
            _ = self.appState.aiTimeoutSeconds
            _ = self.appState.lastAIErrorSummary
            _ = self.appState.includeUsageNote
            _ = self.appState.autoSwitchKeyboard
            _ = self.appState.modelProfiles
            _ = self.appState.activeModelProfileID
            _ = self.appState.appleIntelligenceAvailability
            _ = self.appState.preferredTargetCurrencyCode
            _ = self.appState.exchangeRates
            _ = self.appState.isRefreshingRates
            #if DEBUG
            _ = self.appState.debugFixtureEnabled
            #endif
            self.tableView.reloadData()
        }
    }

    @objc private func doneTapped() {
        appState.isSettingsPresented = false
        dismiss(animated: true)
    }

    private func pushManualModels(autoOpenAdd: Bool = false) {
        let vc = ManualModelsListViewController(appState: appState, autoOpenAdd: autoOpenAdd)
        navigationController?.pushViewController(vc, animated: true)
    }

    private func pushModelSelection() {
        let vc = ModelSelectionViewController(appState: appState)
        navigationController?.pushViewController(vc, animated: true)
    }

    private func pushEngineOrder() {
        let vc = EngineOrderViewController(appState: appState)
        navigationController?.pushViewController(vc, animated: true)
    }

    private func pushPromptManagement() {
        let vc = PromptManagementViewController(appState: appState)
        navigationController?.pushViewController(vc, animated: true)
    }

    // MARK: - Table Data Source

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section)?.title
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .aiAccounts: return accountRows.count
        case .engineRouting: return engineRows.count
        case .cameraAndRates: return 2
        case .system:
            #if DEBUG
            return 3
            #else
            return 2
            #endif
        case .dataAndAbout: return 3
        case .credit: return 1
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let sec = Section(rawValue: indexPath.section) else {
            return UITableViewCell()
        }

        if sec == .credit {
            let cell = tableView.dequeueReusableCell(withIdentifier: "CreditCell", for: indexPath)
            cell.selectionStyle = .none
            cell.backgroundConfiguration = .clear()
            cell.contentConfiguration = UIHostingConfiguration {
                MadeWithAirBuild()
            }
            .margins(.all, 0)
            return cell
        }

        let cell = tableView.dequeueReusableCell(withIdentifier: "DefaultCell", for: indexPath)
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .none
        cell.backgroundConfiguration = nil
        cell.accessibilityIdentifier = nil
        cell.accessibilityTraits.remove(.selected)
        cell.separatorInset = tableView.separatorInset

        switch sec {
        case .aiAccounts:
            configureAccountCell(cell, row: accountRows[indexPath.row])
        case .engineRouting:
            configureEngineCell(cell, row: engineRows[indexPath.row])
        case .cameraAndRates:
            configureCameraRateCell(cell, row: indexPath.row)
        case .system:
            configureSystemCell(cell, row: indexPath.row)
        case .dataAndAbout:
            configureDataCell(cell, row: indexPath.row)
        case .credit:
            break
        }

        return cell
    }

    private func configureAccountCell(_ cell: UITableViewCell, row: AccountRow) {
        switch row {
        case .chatGPT:
            var config = cell.defaultContentConfiguration()
            let logo = makeUniformSettingsTile(assetName: "OpenAILogo", systemName: "sparkles", glyphSize: 16, traits: traitCollection)
            applyLeadingIcon(&config, image: logo, tintColor: .label, cell: cell)
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "terso.chatGPTAuthRow"

            switch appState.chatGPTState {
            case .disconnected:
                config.text = "ChatGPT"
                cell.accessoryView = makeActionLabel("登录")
            case .authenticating:
                config.text = "正在登录…"
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                cell.accessoryView = spinner
                cell.selectionStyle = .none
            case .connected(let subtitle):
                config.text = "ChatGPT"
                if appState.chatGPTMissingPlanScope {
                    config.secondaryText = "未开启套餐共享"
                    config.secondaryTextProperties.color = TersoTheme.uiWarning
                } else {
                    config.secondaryText = "● \(subtitle ?? "已登录")"
                    config.secondaryTextProperties.color = TersoTheme.uiTagPositiveText
                }
                cell.accessoryType = .disclosureIndicator
            case .expired:
                config.text = "ChatGPT"
                config.secondaryText = "已过期"
                config.secondaryTextProperties.color = TersoTheme.uiWarning
                cell.accessoryView = makeActionLabel("登录")
            }
            cell.contentConfiguration = config

        case .chatGPTReconsent:
            var config = cell.defaultContentConfiguration()
            let warnIcon = makeUniformSettingsTile(systemName: "exclamationmark.triangle.fill", glyphSize: 15, traits: traitCollection)
            applyLeadingIcon(&config, image: warnIcon, tintColor: TersoTheme.uiWarning, cell: cell)
            config.text = "重新授权套餐共享"
            config.textProperties.color = TersoTheme.uiWarning
            cell.contentConfiguration = config
            cell.selectionStyle = .default

        case .openRouter:
            var config = cell.defaultContentConfiguration()
            let logo = makeUniformSettingsTile(assetName: "OpenRouterLogo", systemName: "arrow.triangle.branch", glyphSize: 15.5, traits: traitCollection)
            applyLeadingIcon(&config, image: logo, tintColor: .label, cell: cell)
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "terso.openRouterAuthRow"

            switch appState.openRouterState {
            case .disconnected:
                config.text = "OpenRouter"
                cell.accessoryView = makeActionLabel("登录")
            case .authenticating:
                config.text = "正在登录…"
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                cell.accessoryView = spinner
                cell.selectionStyle = .none
            case .connected(let subtitle):
                config.text = "OpenRouter"
                config.secondaryText = "● \(subtitle ?? "已登录")"
                config.secondaryTextProperties.color = TersoTheme.uiTagPositiveText
                cell.accessoryType = .disclosureIndicator
            case .expired:
                config.text = "OpenRouter"
                config.secondaryText = "已过期"
                config.secondaryTextProperties.color = TersoTheme.uiWarning
                cell.accessoryView = makeActionLabel("登录")
            }
            cell.contentConfiguration = config

        case .manualAPIKeys:
            var config = UIListContentConfiguration.valueCell()
            let keyIcon = makeUniformSettingsTile(systemName: "key.fill", glyphSize: 15.5, traits: traitCollection)
            applyLeadingIcon(&config, image: keyIcon, tintColor: .label, cell: cell)
            config.text = "API 密钥"
            config.secondaryText = appState.modelProfiles.isEmpty ? "未配置" : "\(appState.modelProfiles.count) 项"
            config.secondaryTextProperties.numberOfLines = 1
            cell.contentConfiguration = config
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "terso.manualAPIKeysRow"
        }
    }

    private func makeActionLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textColor = TersoTheme.uiAccent
        label.sizeToFit()
        return label
    }

    private func configureEngineCell(_ cell: UITableViewCell, row: EngineRow) {
        switch row {
        case .modelSelection:
            var config = UIListContentConfiguration.valueCell()
            config.text = "模型配置"
            config.textProperties.numberOfLines = 1
            config.secondaryText = appState.activeModelDisplayName
            config.secondaryTextProperties.numberOfLines = 1
            cell.contentConfiguration = config
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "terso.modelSelectionRow"

        case .autoOrder:
            var config = UIListContentConfiguration.valueCell()
            config.text = "自动顺序"
            config.textProperties.numberOfLines = 1
            config.secondaryText = appState.engineOrderSummary
            config.secondaryTextProperties.numberOfLines = 1
            cell.contentConfiguration = config
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "terso.engineOrderRow"

        case .promptManagement:
            var config = UIListContentConfiguration.valueCell()
            config.text = "提示词管理"
            config.textProperties.numberOfLines = 1
            config.secondaryText = appState.hasAnyCustomPrompt ? "已自定义" : "默认"
            config.secondaryTextProperties.numberOfLines = 1
            cell.contentConfiguration = config
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "terso.promptManagementRow"

        case .aiTimeout:
            var config = cell.defaultContentConfiguration()
            config.text = "超时切换"
            config.textProperties.numberOfLines = 1
            cell.contentConfiguration = config
            cell.accessoryView = makePopUpButton(
                label: "超时切换",
                actions: AITimeoutOption.allCases.map { option in
                    UIAction(
                        title: option.displayName,
                        state: abs(option.rawValue - appState.aiTimeoutSeconds) < 0.05 ? .on : .off
                    ) { [weak self] _ in
                        self?.appState.aiTimeoutSeconds = option.rawValue
                    }
                },
                maxWidth: 120
            )

        case .appleIntelligence:
            var config = UIListContentConfiguration.valueCell()
            config.text = "Apple 智能"
            config.secondaryText = appState.appleIntelligenceAvailability.settingsStatusText
            cell.contentConfiguration = config

        case .usageNote:
            var config = cell.defaultContentConfiguration()
            config.text = "表达说明"
            cell.contentConfiguration = config
            let toggle = UISwitch()
            toggle.isOn = appState.includeUsageNote
            toggle.addTarget(self, action: #selector(usageNoteSwitchChanged(_:)), for: .valueChanged)
            cell.accessoryView = toggle
        }
    }

    private func configureCameraRateCell(_ cell: UITableViewCell, row: Int) {
        if row == 0 {
            var config = cell.defaultContentConfiguration()
            config.text = "换算币种"
            cell.contentConfiguration = config
            var actions: [UIAction] = [
                UIAction(title: "自动匹配目标语言", state: appState.preferredTargetCurrencyCode == nil ? .on : .off) { [weak self] _ in
                    self?.appState.preferredTargetCurrencyCode = nil
                },
            ]
            actions.append(contentsOf: CurrencyInfo.supported.map { info in
                UIAction(title: info.menuTitle, state: appState.preferredTargetCurrencyCode == info.code ? .on : .off) { [weak self] _ in
                    self?.appState.preferredTargetCurrencyCode = info.code
                }
            })
            cell.accessoryView = makePopUpButton(label: "换算币种", actions: actions)
        } else {
            var config = UIListContentConfiguration.valueCell()
            config.text = "汇率更新"
            if appState.isRefreshingRates {
                config.secondaryText = "更新中…"
            } else if let rates = appState.exchangeRates {
                config.secondaryText = rates.shortUpdateTime
            } else {
                config.secondaryText = "未更新"
            }
            cell.contentConfiguration = config
            cell.selectionStyle = .default
        }
    }

    private func configureSystemCell(_ cell: UITableViewCell, row: Int) {
        switch row {
        case 0:
            var config = cell.defaultContentConfiguration()
            config.text = "自动切键盘"
            cell.contentConfiguration = config
            let toggle = UISwitch()
            toggle.isOn = appState.autoSwitchKeyboard
            toggle.accessibilityIdentifier = "terso.autoSwitchKeyboardToggle"
            toggle.addTarget(self, action: #selector(autoKeyboardSwitchChanged(_:)), for: .valueChanged)
            cell.accessoryView = toggle
        case 1:
            var config = cell.defaultContentConfiguration()
            config.text = "离线语言包"
            cell.contentConfiguration = config
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        default:
            #if DEBUG
            var config = cell.defaultContentConfiguration()
            config.text = "模拟器演示"
            cell.contentConfiguration = config
            let toggle = UISwitch()
            toggle.isOn = appState.debugFixtureEnabled
            toggle.accessibilityIdentifier = "terso.debugFixtureToggle"
            toggle.addTarget(self, action: #selector(debugFixtureSwitchChanged(_:)), for: .valueChanged)
            cell.accessoryView = toggle
            #endif
        }
    }

    private func configureDataCell(_ cell: UITableViewCell, row: Int) {
        switch row {
        case 0:
            var config = cell.defaultContentConfiguration()
            config.text = "清空历史"
            config.textProperties.color = .systemRed
            cell.contentConfiguration = config
            cell.selectionStyle = .default
        case 1:
            var config = cell.defaultContentConfiguration()
            config.text = "意见反馈"
            cell.contentConfiguration = config
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        default:
            var config = UIListContentConfiguration.valueCell()
            config.text = "版本"
            config.secondaryText = appVersionText
            cell.contentConfiguration = config
        }
    }

    // MARK: - Selection Handling

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let sec = Section(rawValue: indexPath.section) else { return }

        switch sec {
        case .aiAccounts:
            switch accountRows[indexPath.row] {
            case .chatGPT:
                handleChatGPTTapped()
            case .chatGPTReconsent:
                startChatGPTLogin(forceConsent: true)
            case .openRouter:
                handleOpenRouterTapped()
            case .manualAPIKeys:
                pushManualModels()
            }
        case .engineRouting:
            switch engineRows[indexPath.row] {
            case .modelSelection:
                pushModelSelection()
            case .autoOrder:
                pushEngineOrder()
            case .promptManagement:
                pushPromptManagement()
            default:
                break
            }
        case .cameraAndRates:
            if indexPath.row == 1 {
                appState.refreshExchangeRatesIfNeeded(force: true)
            }
        case .system:
            if indexPath.row == 1 {
                appState.openSystemSettings()
            }
        case .dataAndAbout:
            if indexPath.row == 0 {
                confirmClearHistory()
            } else if indexPath.row == 1 {
                let feedbackVC = UIHostingController(rootView: FeedbackView())
                present(feedbackVC, animated: true)
            }
        default:
            break
        }
    }

    private func handleChatGPTTapped() {
        switch appState.chatGPTState {
        case .authenticating:
            return
        case .connected:
            let alert = UIAlertController(title: "退出 ChatGPT？", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "退出登录", style: .destructive) { [weak self] _ in
                self?.appState.signOutChatGPT()
            })
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(alert, animated: true)
        case .disconnected, .expired:
            startChatGPTLogin(forceConsent: false)
        }
    }

    private func startChatGPTLogin(forceConsent: Bool) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.appState.signInWithChatGPT(anchor: self.view.window, forceConsent: forceConsent)
            } catch let error as OAuthError {
                self.presentOAuthErrorAlert(error, retryAction: { [weak self] in self?.startChatGPTLogin(forceConsent: forceConsent) })
            } catch {
                self.presentOAuthErrorAlert(.networkOrExpired(error.localizedDescription), retryAction: { [weak self] in self?.startChatGPTLogin(forceConsent: forceConsent) })
            }
        }
    }

    private func handleOpenRouterTapped() {
        switch appState.openRouterState {
        case .authenticating:
            return
        case .connected:
            let alert = UIAlertController(title: "退出 OpenRouter？", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "退出登录", style: .destructive) { [weak self] _ in
                self?.appState.signOutOpenRouter()
            })
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(alert, animated: true)
        case .disconnected, .expired:
            startOpenRouterLogin()
        }
    }

    private func startOpenRouterLogin() {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.appState.signInWithOpenRouter(anchor: self.view.window)
            } catch let error as OAuthError {
                self.presentOAuthErrorAlert(error, retryAction: { [weak self] in self?.startOpenRouterLogin() })
            } catch {
                self.presentOAuthErrorAlert(.networkOrExpired(error.localizedDescription), retryAction: { [weak self] in self?.startOpenRouterLogin() })
            }
        }
    }

    private func presentOAuthErrorAlert(_ error: OAuthError, retryAction: @escaping () -> Void) {
        guard error != .userCancelled else { return }
        let alert = UIAlertController(title: error.alertTitle, message: error.errorDescription, preferredStyle: .alert)
        switch error {
        case .chatGPTRegistrationRestricted, .chatGPTRegionUnavailable:
            alert.addAction(UIAlertAction(title: "登录 OpenRouter", style: .default) { [weak self] _ in
                self?.startOpenRouterLogin()
            })
            alert.addAction(UIAlertAction(title: "手动配置密钥", style: .default) { [weak self] _ in
                self?.pushManualModels(autoOpenAdd: true)
            })
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        case .networkOrExpired:
            alert.addAction(UIAlertAction(title: "重试", style: .default) { _ in
                retryAction()
            })
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        case .userCancelled:
            return
        }
        present(alert, animated: true)
    }

    private func confirmClearHistory() {
        let alert = UIAlertController(title: "清空翻译历史？", message: "已收藏内容将保留。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
            self?.appState.clearUnfavoritedHistory()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func usageNoteSwitchChanged(_ sender: UISwitch) {
        appState.includeUsageNote = sender.isOn
    }

    @objc private func autoKeyboardSwitchChanged(_ sender: UISwitch) {
        appState.autoSwitchKeyboard = sender.isOn
    }

    #if DEBUG
    @objc private func debugFixtureSwitchChanged(_ sender: UISwitch) {
        appState.debugFixtureEnabled = sender.isOn
    }
    #endif
}

// MARK: - Secondary Page: Unified Model Selection, Reasoning Effort & Connection Test

final class ModelSelectionViewController: UITableViewController {
    private enum ConnectedEntry: Equatable {
        case chatGPT
        case openRouter
        case manualProfile(UUID)
    }

    private enum ParamRow {
        case chatGPTModel
        case openRouterTextModel
        case openRouterVisionModel
        case manualTextModel
        case manualVisionModel
        case manualEdit
        case reasoningEffort
    }

    private let appState: AppState
    private let observer = StateObserver()

    private var connectedEntries: [ConnectedEntry] {
        var list: [ConnectedEntry] = []
        if appState.chatGPTState.isConnected { list.append(.chatGPT) }
        if appState.openRouterState.isConnected { list.append(.openRouter) }
        for profile in appState.modelProfiles {
            if let key = appState.keychain.loadKey(for: profile.id),
               !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                list.append(.manualProfile(profile.id))
            }
        }
        return list
    }

    private var activeEntry: ConnectedEntry? {
        guard let channel = appState.effectivePrimaryAIChannel else { return nil }
        switch channel {
        case .chatGPT: return .chatGPT
        case .openRouter: return .openRouter
        case .manualProfile:
            if let id = appState.activeModelProfile?.id {
                return .manualProfile(id)
            }
            return nil
        }
    }

    private var paramRows: [ParamRow] {
        guard let active = activeEntry else { return [] }
        var rows: [ParamRow] = []
        switch active {
        case .chatGPT:
            rows.append(.chatGPTModel)
        case .openRouter:
            rows.append(.openRouterTextModel)
            rows.append(.openRouterVisionModel)
        case .manualProfile:
            rows.append(.manualTextModel)
            rows.append(.manualVisionModel)
            rows.append(.manualEdit)
        }
        if !appState.activeSupportedReasoningLevels.isEmpty {
            rows.append(.reasoningEffort)
        }
        return rows
    }

    init(appState: AppState) {
        self.appState = appState
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "模型配置"
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ModelSelCell")

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (vc: ModelSelectionViewController, _) in
            vc.tableView.reloadData()
        }

        if appState.chatGPTState.isConnected && appState.chatGPTAvailableModels.isEmpty {
            Task { await appState.refreshChatGPTModels() }
        }
        if appState.openRouterState.isConnected && appState.openRouterCatalog.isEmpty {
            Task { await appState.refreshOpenRouterModels() }
        }

        observer.start { [weak self] in
            guard let self else { return }
            _ = self.appState.chatGPTState
            _ = self.appState.chatGPTModelSlug
            _ = self.appState.chatGPTAvailableModels
            _ = self.appState.isRefreshingChatGPTModels
            _ = self.appState.chatGPTConnectionTest
            _ = self.appState.openRouterState
            _ = self.appState.openRouterTextModel
            _ = self.appState.openRouterVisionModel
            _ = self.appState.openRouterCatalog
            _ = self.appState.isRefreshingOpenRouterModels
            _ = self.appState.openRouterConnectionTest
            _ = self.appState.manualConnectionTest
            _ = self.appState.preferredAIChannel
            _ = self.appState.modelProfiles
            _ = self.appState.activeModelProfileID
            _ = self.appState.reasoningEffort
            _ = self.appState.lastAIErrorSummary
            self.updateEmptyState()
            self.tableView.reloadData()
        }
    }

    private func updateEmptyState() {
        if connectedEntries.isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "cpu")
            config.text = "暂无已接入模型"
            config.secondaryText = "请先在「授权」中登录账号或添加 API 密钥"
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        connectedEntries.isEmpty ? 0 : 3
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: "已接入"
        case 1: "模型与思考"
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return connectedEntries.count
        case 1: return paramRows.count
        default: return 1
        }
    }

    private var activeConnectionTest: ConnectionTestResult {
        switch appState.effectivePrimaryAIChannel {
        case .chatGPT: appState.chatGPTConnectionTest
        case .openRouter: appState.openRouterConnectionTest
        case .manualProfile: appState.manualConnectionTest
        case nil: .idle
        }
    }

    private var activeStatusFooterInfo: (color: UIColor, text: String)? {
        switch activeConnectionTest {
        case .success(let ms):
            return (TersoTheme.uiTagPositiveText, "连接成功 · \(ms) ms")
        case .failure(let msg) where !msg.isEmpty:
            return (.systemRed, msg)
        default:
            if let summary = appState.lastAIErrorSummary, !summary.isEmpty {
                return (.systemRed, summary)
            }
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        guard section == 2, let info = activeStatusFooterInfo else { return nil }
        let container = UIView()
        let dot = UIView()
        dot.backgroundColor = info.color
        dot.layer.cornerRadius = 3.5
        dot.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = info.text
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(dot)
        container.addSubview(label)
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            dot.topAnchor.constraint(equalTo: container.topAnchor, constant: 13),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),

            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
        ])
        return container
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ModelSelCell", for: indexPath)
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = nil
        cell.separatorInset = tableView.separatorInset

        switch indexPath.section {
        case 0:
            let entry = connectedEntries[indexPath.row]
            let isSelected = (entry == activeEntry)
            var config = cell.defaultContentConfiguration()
            cell.selectionStyle = .default
            cell.accessoryType = isSelected ? .checkmark : .none
            switch entry {
            case .chatGPT:
                let logo = makeUniformSettingsTile(assetName: "OpenAILogo", systemName: "sparkles", glyphSize: 16, traits: traitCollection)
                applyLeadingIcon(&config, image: logo, tintColor: .label, cell: cell)
                config.text = "ChatGPT"
            case .openRouter:
                let logo = makeUniformSettingsTile(assetName: "OpenRouterLogo", systemName: "arrow.triangle.branch", glyphSize: 15.5, traits: traitCollection)
                applyLeadingIcon(&config, image: logo, tintColor: .label, cell: cell)
                config.text = "OpenRouter"
            case .manualProfile(let id):
                let profile = appState.modelProfiles.first(where: { $0.id == id })
                let keyIcon = makeUniformSettingsTile(systemName: "key.fill", glyphSize: 15.5, traits: traitCollection)
                applyLeadingIcon(&config, image: keyIcon, tintColor: .label, cell: cell)
                config.text = profile?.name ?? "API 密钥"
            }
            cell.contentConfiguration = config

        case 1:
            configureParamCell(cell, row: paramRows[indexPath.row])

        default:
            configureTestCell(cell)
        }
        return cell
    }

    private func configureParamCell(_ cell: UITableViewCell, row: ParamRow) {
        switch row {
        case .chatGPTModel:
            var config = cell.defaultContentConfiguration()
            config.text = "模型"
            config.textProperties.numberOfLines = 1
            cell.contentConfiguration = config
            let models: [ChatGPTModelOption] = appState.chatGPTAvailableModels.isEmpty
                ? [
                    ChatGPTModelOption(slug: "gpt-6.2-sol", displayName: "GPT-6.2 Sol"),
                    ChatGPTModelOption(slug: "gpt-6.1-terra", displayName: "GPT-6.1 Terra"),
                    ChatGPTModelOption(slug: "gpt-6-luna", displayName: "GPT-6 Luna"),
                    ChatGPTModelOption(slug: "gpt-6.3-astra", displayName: "GPT-6.3 Astra"),
                ]
                : appState.chatGPTAvailableModels
            let activeSlug = appState.chatGPTModelSlug ?? models.first?.slug ?? "gpt-6.2-sol"
            var actions = models.map { option in
                UIAction(title: option.displayName, state: option.slug == activeSlug ? .on : .off) { [weak self] _ in
                    self?.appState.chatGPTModelSlug = option.slug
                }
            }
            actions.append(UIAction(
                title: appState.isRefreshingChatGPTModels ? "正在刷新…" : "在线刷新模型列表",
                image: UIImage(systemName: "arrow.clockwise")
            ) { [weak self] _ in
                guard let self else { return }
                Task { await self.appState.refreshChatGPTModels() }
            })
            cell.accessoryView = makePopUpButton(label: "模型", actions: actions, maxWidth: 200)

        case .openRouterTextModel:
            var config = cell.defaultContentConfiguration()
            config.text = "文字模型"
            config.textProperties.numberOfLines = 1
            cell.contentConfiguration = config
            let options = resolvedOpenRouterOptions(visionOnly: false)
            var actions = options.map { option in
                UIAction(title: option.displayName, state: option.id == appState.openRouterTextModel ? .on : .off) { [weak self] _ in
                    self?.appState.openRouterTextModel = option.id
                }
            }
            actions.append(UIAction(
                title: appState.isRefreshingOpenRouterModels ? "正在刷新…" : "在线刷新模型列表",
                image: UIImage(systemName: "arrow.clockwise")
            ) { [weak self] _ in
                guard let self else { return }
                Task { await self.appState.refreshOpenRouterModels() }
            })
            cell.accessoryView = makePopUpButton(label: "文字模型", actions: actions, maxWidth: 200)

        case .openRouterVisionModel:
            var config = cell.defaultContentConfiguration()
            config.text = "识图模型"
            config.textProperties.numberOfLines = 1
            cell.contentConfiguration = config
            let options = resolvedOpenRouterOptions(visionOnly: true)
            var actions = options.map { option in
                UIAction(title: option.displayName, state: option.id == appState.openRouterVisionModel ? .on : .off) { [weak self] _ in
                    self?.appState.openRouterVisionModel = option.id
                }
            }
            actions.append(UIAction(
                title: appState.isRefreshingOpenRouterModels ? "正在刷新…" : "在线刷新模型列表",
                image: UIImage(systemName: "arrow.clockwise")
            ) { [weak self] _ in
                guard let self else { return }
                Task { await self.appState.refreshOpenRouterModels() }
            })
            cell.accessoryView = makePopUpButton(label: "识图模型", actions: actions, maxWidth: 200)

        case .manualTextModel:
            var config = UIListContentConfiguration.valueCell()
            config.text = "文字模型"
            config.secondaryText = appState.activeModelProfile?.modelName
            config.secondaryTextProperties.numberOfLines = 1
            cell.contentConfiguration = config

        case .manualVisionModel:
            var config = UIListContentConfiguration.valueCell()
            config.text = "识图模型"
            config.secondaryText = appState.activeModelProfile?.effectiveVisionModelName
            config.secondaryTextProperties.numberOfLines = 1
            cell.contentConfiguration = config

        case .manualEdit:
            var config = cell.defaultContentConfiguration()
            config.text = "编辑模型配置"
            config.textProperties.color = view.tintColor
            cell.contentConfiguration = config
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default

        case .reasoningEffort:
            var config = cell.defaultContentConfiguration()
            config.text = "思考强度"
            config.textProperties.numberOfLines = 1
            cell.contentConfiguration = config
            cell.accessibilityIdentifier = "terso.reasoningEffortRow"
            let levels = appState.activeSupportedReasoningLevels
            let current = levels.contains(appState.reasoningEffort) ? appState.reasoningEffort : (levels.first ?? .low)
            cell.accessoryView = makePopUpButton(
                label: "思考强度",
                actions: levels.map { effort in
                    UIAction(title: effort.displayName, state: effort == current ? .on : .off) { [weak self] _ in
                        self?.appState.reasoningEffort = effort
                    }
                },
                maxWidth: 140
            )
        }
    }

    private func configureTestCell(_ cell: UITableViewCell) {
        let result = activeConnectionTest
        cell.selectionStyle = result == .testing ? .none : .default
        var config = cell.defaultContentConfiguration()
        config.text = result == .testing ? "测试中…" : "测试连接"
        config.textProperties.color = result == .testing ? .tertiaryLabel : view.tintColor
        config.textProperties.numberOfLines = 1
        if result == .testing {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            cell.accessoryView = spinner
        }
        cell.contentConfiguration = config
    }

    private func resolvedOpenRouterOptions(visionOnly: Bool) -> [OpenRouterModelOption] {
        if !appState.openRouterCatalog.isEmpty {
            let filtered = visionOnly ? appState.openRouterCatalog.filter(\.supportsVision) : appState.openRouterCatalog
            var mapped = filtered.map { OpenRouterModelOption(id: $0.id, displayName: $0.displayName, supportsVision: $0.supportsVision) }
            let current = visionOnly ? appState.openRouterVisionModel : appState.openRouterTextModel
            if !mapped.contains(where: { $0.id == current }) {
                mapped.insert(OpenRouterModelOption(id: current, displayName: OpenRouterModelOption.displayName(for: current)), at: 0)
            }
            return mapped
        }
        return visionOnly ? OpenRouterModelOption.visionPresets : OpenRouterModelOption.textPresets
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch indexPath.section {
        case 0:
            let entry = connectedEntries[indexPath.row]
            UISelectionFeedbackGenerator().selectionChanged()
            switch entry {
            case .chatGPT:
                appState.preferredAIChannel = .chatGPT
            case .openRouter:
                appState.preferredAIChannel = .openRouter
            case .manualProfile(let id):
                if let profile = appState.modelProfiles.first(where: { $0.id == id }) {
                    appState.selectModelProfile(profile)
                    appState.preferredAIChannel = .manualProfile
                }
            }
        case 1:
            if paramRows[indexPath.row] == .manualEdit, let profile = appState.activeModelProfile {
                let editor = ModelConfigEditorViewController(appState: appState, editingProfile: profile)
                navigationController?.pushViewController(editor, animated: true)
            }
        case 2:
            guard indexPath.row == 0 else { return }
            switch appState.effectivePrimaryAIChannel {
            case .chatGPT:
                appState.testChatGPTConnection()
            case .openRouter:
                appState.testOpenRouterConnection()
            case .manualProfile:
                appState.testManualProfileConnection()
            case nil:
                break
            }
        default:
            break
        }
    }
}

// MARK: - Secondary Page: Manual API Key Configurations

final class ManualModelsListViewController: UITableViewController {
    private let appState: AppState
    private let observer = StateObserver()
    private var autoOpenAdd: Bool

    init(appState: AppState, autoOpenAdd: Bool = false) {
        self.appState = appState
        self.autoOpenAdd = autoOpenAdd
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "API 密钥"
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ModelCell")

        observer.start { [weak self] in
            guard let self else { return }
            _ = self.appState.modelProfiles
            _ = self.appState.activeModelProfileID
            self.tableView.reloadData()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if autoOpenAdd {
            autoOpenAdd = false
            pushEditor(editing: nil)
        }
    }

    private func pushEditor(editing profile: ModelProfile?) {
        let editor = ModelConfigEditorViewController(appState: appState, editingProfile: profile)
        navigationController?.pushViewController(editor, animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        appState.modelProfiles.count + 1
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ModelCell", for: indexPath)
        cell.accessoryType = .none
        cell.accessibilityTraits.remove(.selected)

        if indexPath.row < appState.modelProfiles.count {
            let profile = appState.modelProfiles[indexPath.row]
            var config = cell.defaultContentConfiguration()
            config.text = profile.name
            config.secondaryText = profile.subtitle
            if appState.activeModelProfile?.id == profile.id {
                config.image = UIImage(systemName: "checkmark")
                cell.accessibilityTraits.insert(.selected)
            }
            cell.contentConfiguration = config
            cell.accessoryType = .detailButton
        } else {
            var config = cell.defaultContentConfiguration()
            config.text = "添加模型"
            config.textProperties.color = view.tintColor
            config.image = UIImage(systemName: "plus.circle.fill")
            config.imageProperties.tintColor = view.tintColor
            cell.contentConfiguration = config
            cell.accessibilityIdentifier = "terso.addModelProfileButton"
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.row < appState.modelProfiles.count {
            appState.selectModelProfile(appState.modelProfiles[indexPath.row])
        } else {
            pushEditor(editing: nil)
        }
    }

    override func tableView(_ tableView: UITableView, accessoryButtonTappedForRowWith indexPath: IndexPath) {
        guard appState.modelProfiles.indices.contains(indexPath.row) else { return }
        pushEditor(editing: appState.modelProfiles[indexPath.row])
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        indexPath.row < appState.modelProfiles.count
    }

    override func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        guard editingStyle == .delete, indexPath.row < appState.modelProfiles.count else { return }
        appState.deleteModelProfile(appState.modelProfiles[indexPath.row])
    }
}

// MARK: - Native UIKit Model Configuration Editor (Zero Footers + Live Model Fetch)

final class ModelConfigEditorViewController: UITableViewController {
    private let appState: AppState
    private let editingProfile: ModelProfile?

    private var preset: ModelPreset
    private var name: String
    private var baseURL: String
    private var modelName: String
    private var visionModelName: String
    private var apiKey: String
    private var revealKey = false
    private var testResult: ConnectionTestResult = .idle
    private var isFetchingModels = false
    private var fetchModelsMessage: String?
    private var fetchedModels: [RemoteModelDescriptor] = []
    private var saveError: String?

    private let nameField = UITextField()
    private let urlField = UITextField()
    private let modelField = UITextField()
    private let visionField = UITextField()
    private let keyField = UITextField()
    private let revealButton = UIButton(type: .system)
    private var saveItem: UIBarButtonItem!

    init(appState: AppState, editingProfile: ModelProfile?) {
        self.appState = appState
        self.editingProfile = editingProfile
        if let profile = editingProfile {
            self.preset = profile.preset
            self.name = profile.name
            self.baseURL = profile.baseURL
            self.modelName = profile.modelName
            self.visionModelName = profile.visionModelName ?? ""
            self.apiKey = appState.keychain.loadKey(for: profile.id) ?? ""
        } else {
            self.preset = .openAI
            self.name = ModelPreset.openAI.defaultProfileName
            self.baseURL = ModelPreset.openAI.defaultBaseURL
            self.modelName = ModelPreset.openAI.defaultModelName
            self.visionModelName = ModelPreset.openAI.defaultVisionModelName
            self.apiKey = ""
        }
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canFetchModels: Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isFetchingModels
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = editingProfile == nil ? "添加模型" : "编辑模型"
        navigationItem.largeTitleDisplayMode = .never
        tableView.keyboardDismissMode = .interactive

        saveItem = UIBarButtonItem(title: "保存", style: .prominent, target: self, action: #selector(saveTapped))
        saveItem.accessibilityIdentifier = "terso.saveModelButton"
        navigationItem.rightBarButtonItem = saveItem

        configureFields()
        updateSaveEnabled()
    }

    private func configureFields() {
        nameField.placeholder = "常用模型"
        nameField.text = name
        nameField.textAlignment = .right
        nameField.clearButtonMode = .whileEditing
        nameField.accessibilityIdentifier = "terso.modelNameField"
        nameField.addTarget(self, action: #selector(fieldsChanged), for: .editingChanged)

        urlField.placeholder = "https://api.openai.com/v1"
        urlField.text = baseURL
        urlField.textAlignment = .right
        urlField.keyboardType = .URL
        urlField.autocapitalizationType = .none
        urlField.autocorrectionType = .no
        urlField.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        urlField.accessibilityIdentifier = "terso.modelURLField"
        urlField.addTarget(self, action: #selector(fieldsChanged), for: .editingChanged)

        modelField.placeholder = "gpt-6.2-sol"
        modelField.text = modelName
        modelField.textAlignment = .right
        modelField.autocapitalizationType = .none
        modelField.autocorrectionType = .no
        modelField.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        modelField.accessibilityIdentifier = "terso.modelIDField"
        modelField.addTarget(self, action: #selector(fieldsChanged), for: .editingChanged)

        visionField.placeholder = "选填，默认同上"
        visionField.text = visionModelName
        visionField.textAlignment = .right
        visionField.autocapitalizationType = .none
        visionField.autocorrectionType = .no
        visionField.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        visionField.accessibilityIdentifier = "terso.visionModelIDField"
        visionField.addTarget(self, action: #selector(fieldsChanged), for: .editingChanged)

        keyField.placeholder = "API 密钥"
        keyField.text = apiKey
        keyField.textAlignment = .right
        keyField.autocapitalizationType = .none
        keyField.autocorrectionType = .no
        keyField.isSecureTextEntry = true
        keyField.textContentType = .oneTimeCode
        keyField.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        keyField.accessibilityIdentifier = "terso.modelKeyField"
        keyField.addTarget(self, action: #selector(fieldsChanged), for: .editingChanged)

        revealButton.addTarget(self, action: #selector(toggleRevealKey), for: .touchUpInside)
        updateRevealButton()
    }

    private func applyPreset(_ newPreset: ModelPreset) {
        preset = newPreset
        testResult = .idle
        fetchedModels = []
        fetchModelsMessage = nil
        if newPreset != .custom {
            baseURL = newPreset.defaultBaseURL
            modelName = newPreset.defaultModelName
            visionModelName = newPreset.defaultVisionModelName
            urlField.text = baseURL
            modelField.text = modelName
            visionField.text = visionModelName
            if editingProfile == nil {
                name = newPreset.defaultProfileName
                nameField.text = name
            }
        }
        updateSaveEnabled()
        tableView.reloadRows(at: [IndexPath(row: 0, section: 0)], with: .none)
        tableView.reloadSections(IndexSet(integer: 1), with: .none)
    }

    private func updateRevealButton() {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: revealKey ? "eye.slash" : "eye")
        revealButton.configuration = config
        revealButton.accessibilityLabel = revealKey ? "隐藏" : "显示"
    }

    private func updateSaveEnabled() {
        saveItem.isEnabled = canSave
    }

    @objc private func fieldsChanged() {
        name = nameField.text ?? ""
        baseURL = urlField.text ?? ""
        modelName = modelField.text ?? ""
        visionModelName = visionField.text ?? ""
        apiKey = keyField.text ?? ""
        updateSaveEnabled()
        tableView.reloadSections(IndexSet(integer: 1), with: .none)
    }

    @objc private func toggleRevealKey() {
        revealKey.toggle()
        keyField.isSecureTextEntry = !revealKey
        updateRevealButton()
    }

    @objc private func saveTapped() {
        let trimmedVision = visionModelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = ModelProfile(
            id: editingProfile?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            preset: preset,
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            modelName: modelName.trimmingCharacters(in: .whitespacesAndNewlines),
            visionModelName: trimmedVision.isEmpty ? nil : trimmedVision,
            createdAt: editingProfile?.createdAt ?? .now
        )
        do {
            try appState.saveModelProfile(profile, apiKey: apiKey)
            navigationController?.popViewController(animated: true)
        } catch {
            saveError = error.localizedDescription
            tableView.reloadData()
        }
    }

    private func runConnectionTest() {
        guard canSave, testResult != .testing else { return }
        view.endEditing(true)
        let candidate = ModelProfile(
            id: editingProfile?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            preset: preset,
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            modelName: modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        testResult = .testing
        tableView.reloadSections(IndexSet(integer: 1), with: .none)
        Task { [weak self] in
            guard let self else { return }
            let result = await self.appState.customModelService.testConnection(profile: candidate, apiKey: self.apiKey)
            self.testResult = result
            self.tableView.reloadSections(IndexSet(integer: 1), with: .none)
        }
    }

    private func runFetchAvailableModels() {
        guard canFetchModels else { return }
        view.endEditing(true)
        isFetchingModels = true
        fetchModelsMessage = nil
        tableView.reloadSections(IndexSet(integer: 1), with: .none)
        let currentURL = baseURL
        let currentKey = apiKey
        Task { [weak self] in
            guard let self else { return }
            do {
                let list = try await self.appState.modelCatalogService.fetchOpenAICompatibleModels(
                    baseURL: currentURL,
                    apiKey: currentKey
                )
                self.isFetchingModels = false
                self.fetchedModels = list
                if list.isEmpty {
                    self.fetchModelsMessage = "未返回可用模型"
                } else {
                    self.fetchModelsMessage = "已拉取 \(list.count) 个模型"
                    self.presentFetchedModelPicker(models: list)
                }
            } catch {
                self.isFetchingModels = false
                self.fetchModelsMessage = (error as? LocalizedError)?.errorDescription ?? "拉取失败"
            }
            self.tableView.reloadSections(IndexSet(integer: 1), with: .none)
        }
    }

    private func presentFetchedModelPicker(models: [RemoteModelDescriptor]) {
        let alert = UIAlertController(title: "选择最新模型", message: nil, preferredStyle: .actionSheet)
        for item in models.prefix(12) {
            alert.addAction(UIAlertAction(title: item.id, style: .default) { [weak self] _ in
                guard let self else { return }
                self.modelName = item.id
                self.modelField.text = item.id
                if self.visionModelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || self.editingProfile == nil {
                    self.visionModelName = item.id
                    self.visionField.text = item.id
                }
                self.updateSaveEnabled()
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let pop = alert.popoverPresentationController {
            pop.sourceView = tableView
            pop.sourceRect = CGRect(x: tableView.bounds.midX, y: tableView.bounds.midY, width: 1, height: 1)
        }
        present(alert, animated: true)
    }

    // MARK: - Table Data Source

    override func numberOfSections(in tableView: UITableView) -> Int {
        var count = 2
        if saveError != nil { count += 1 }
        if editingProfile != nil { count += 1 }
        return count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: 6
        case 1: 2
        default: 1
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            switch indexPath.row {
            case 0:
                let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
                var config = cell.defaultContentConfiguration()
                config.text = "预设"
                config.textProperties.numberOfLines = 1
                cell.contentConfiguration = config
                cell.selectionStyle = .none
                cell.accessoryView = makePopUpButton(label: "预设", actions: ModelPreset.allCases.map { item in
                    UIAction(title: item.displayName, state: item == preset ? .on : .off) { [weak self] _ in
                        self?.applyPreset(item)
                    }
                }, maxWidth: 185)
                return cell
            case 1: return makeFieldCell(title: "名称", field: nameField)
            case 2: return makeFieldCell(title: "接口地址", field: urlField)
            case 3: return makeFieldCell(title: "文字模型", field: modelField)
            case 4: return makeFieldCell(title: "识图模型", field: visionField)
            default: return makeFieldCell(title: "访问密钥", field: keyField, trailing: revealButton)
            }
        }

        if indexPath.section == 1 {
            if indexPath.row == 0 {
                let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
                cell.selectionStyle = canFetchModels ? .default : .none
                var config = UIListContentConfiguration.valueCell()
                config.text = isFetchingModels ? "正在拉取模型…" : "在线拉取可用模型"
                config.textProperties.color = canFetchModels ? view.tintColor : .tertiaryLabel
                if isFetchingModels {
                    let spinner = UIActivityIndicatorView(style: .medium)
                    spinner.startAnimating()
                    cell.accessoryView = spinner
                } else if let msg = fetchModelsMessage {
                    config.secondaryText = msg
                }
                cell.contentConfiguration = config
                return cell
            }

            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = (canSave && testResult != .testing) ? .default : .none
            cell.accessibilityIdentifier = "terso.testConnectionButton"

            var config = UIListContentConfiguration.valueCell()
            config.text = testResult == .testing ? "测试中…" : "测试连接"
            config.textProperties.color = canSave && testResult != .testing ? view.tintColor : .tertiaryLabel
            switch testResult {
            case .idle:
                break
            case .testing:
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                cell.accessoryView = spinner
            case .success(let ms):
                config.secondaryText = "连接成功 · \(ms) ms"
            case .failure(let message):
                config.prefersSideBySideTextAndSecondaryText = false
                config.secondaryText = message
                config.secondaryTextProperties.numberOfLines = 0
                config.secondaryTextProperties.color = .systemRed
            }
            cell.contentConfiguration = config
            return cell
        }

        if let saveError, indexPath.section == 2 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            var config = cell.defaultContentConfiguration()
            config.text = saveError
            config.textProperties.color = .systemRed
            config.textProperties.font = .preferredFont(forTextStyle: .footnote)
            cell.contentConfiguration = config
            return cell
        }

        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var config = cell.defaultContentConfiguration()
        config.text = "删除"
        config.textProperties.color = .systemRed
        cell.contentConfiguration = config
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 1 {
            if indexPath.row == 0 {
                runFetchAvailableModels()
            } else {
                runConnectionTest()
            }
        } else if let editingProfile, indexPath.section == numberOfSections(in: tableView) - 1 {
            appState.deleteModelProfile(editingProfile)
            navigationController?.popViewController(animated: true)
        }
    }

    private func makeFieldCell(title: String, field: UITextField, trailing: UIView? = nil) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none

        field.accessibilityLabel = title
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 1
        label.sizeToFit()

        let leftPadding: CGFloat = 14
        let containerWidth = max(label.bounds.width + leftPadding, 86)
        let leftContainer = UIView(frame: CGRect(x: 0, y: 0, width: containerWidth, height: max(label.bounds.height, 24)))
        label.frame = CGRect(x: 0, y: (leftContainer.bounds.height - label.bounds.height) / 2, width: label.bounds.width, height: label.bounds.height)
        leftContainer.addSubview(label)
        field.leftView = leftContainer
        field.leftViewMode = .always

        if let trailing {
            trailing.sizeToFit()
            field.rightView = trailing
            field.rightViewMode = .always
        }
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(field)
        let margins = cell.contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            field.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
            field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        return cell
    }
}

// MARK: - Native Drag-to-Reorder Engine Priority Controller

final class EngineOrderViewController: UITableViewController {
    private let appState: AppState

    init(appState: AppState) {
        self.appState = appState
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "翻译引擎排序"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "恢复默认",
            style: .plain,
            target: self,
            action: #selector(resetTapped)
        )
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "OrderCell")
        tableView.isEditing = true
    }

    @objc private func resetTapped() {
        UISelectionFeedbackGenerator().selectionChanged()
        appState.resetEngineOrder()
        tableView.reloadSections(IndexSet(integer: 0), with: UIAccessibility.isReduceMotionEnabled ? .none : .automatic)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        nil
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        appState.engineOrder.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "OrderCell", for: indexPath)
        let engine = appState.engineOrder[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = engine.orderListName
        applyLeadingIcon(
            &config,
            image: makeAlignedSymbolIcon(systemName: engine.systemIconName, fitSize: 18),
            tintColor: engine.uiDotColor,
            cell: cell
        )
        cell.contentConfiguration = config
        cell.selectionStyle = .none
        cell.showsReorderControl = true
        return cell
    }

    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
        .none
    }

    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool {
        false
    }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        true
    }

    override func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        UISelectionFeedbackGenerator().selectionChanged()
        appState.moveEngine(from: sourceIndexPath.row, to: destinationIndexPath.row)
        DispatchQueue.main.async { [weak self] in
            self?.tableView.reloadData()
        }
    }
}

// MARK: - Native Prompt Management List & Editor

final class PromptManagementViewController: UITableViewController {
    private let appState: AppState
    private let observer = StateObserver()

    init(appState: AppState) {
        self.appState = appState
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "提示词管理"
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "PromptCell")

        observer.start { [weak self] in
            guard let self else { return }
            _ = self.appState.customPrompts
            _ = self.appState.savedPromptPresets
            self.tableView.reloadData()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        appState.savedPromptPresets.isEmpty ? 1 : 2
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "当前生效提示词" : "已保存预设"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? PromptTarget.allCases.count : appState.savedPromptPresets.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "PromptCell", for: indexPath)
        cell.accessoryType = .disclosureIndicator
        cell.selectionStyle = .default

        if indexPath.section == 0 {
            let target = PromptTarget.allCases[indexPath.row]
            let template = appState.promptTemplate(for: target)
            let isCustom = appState.isPromptCustomized(for: target)

            var config = cell.defaultContentConfiguration()
            config.text = isCustom ? "\(target.displayName) · 已自定义" : target.displayName
            config.secondaryText = template.replacingOccurrences(of: "\n", with: " ")
            config.secondaryTextProperties.numberOfLines = 2
            config.secondaryTextProperties.color = .secondaryLabel
            config.secondaryTextProperties.font = .preferredFont(forTextStyle: .footnote)
            cell.contentConfiguration = config
        } else {
            let preset = appState.savedPromptPresets[indexPath.row]
            var config = cell.defaultContentConfiguration()
            config.text = "\(preset.name) · \(preset.target.shortName)"
            config.secondaryText = preset.body.replacingOccurrences(of: "\n", with: " ")
            config.secondaryTextProperties.numberOfLines = 2
            config.secondaryTextProperties.color = .secondaryLabel
            config.secondaryTextProperties.font = .preferredFont(forTextStyle: .footnote)
            cell.contentConfiguration = config
            cell.accessoryType = .none
        }

        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            let target = PromptTarget.allCases[indexPath.row]
            let editor = PromptEditorViewController(appState: appState, target: target)
            navigationController?.pushViewController(editor, animated: true)
        } else {
            let preset = appState.savedPromptPresets[indexPath.row]
            let alert = UIAlertController(title: preset.name, message: "应用到「\(preset.target.displayName)」？", preferredStyle: .actionSheet)
            alert.addAction(UIAlertAction(title: "立即应用", style: .default) { [weak self] _ in
                self?.appState.applyPromptPreset(preset)
            })
            alert.addAction(UIAlertAction(title: "在编辑器中打开", style: .default) { [weak self] _ in
                guard let self else { return }
                let editor = PromptEditorViewController(appState: self.appState, target: preset.target, initialDraft: preset.body)
                self.navigationController?.pushViewController(editor, animated: true)
            })
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            if let pop = alert.popoverPresentationController, let cell = tableView.cellForRow(at: indexPath) {
                pop.sourceView = cell
                pop.sourceRect = cell.bounds
            }
            present(alert, animated: true)
        }
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        indexPath.section == 1
    }

    override func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        guard indexPath.section == 1, editingStyle == .delete, appState.savedPromptPresets.indices.contains(indexPath.row) else { return }
        appState.deletePromptPreset(appState.savedPromptPresets[indexPath.row])
    }
}

final class PromptEditorViewController: UIViewController {
    private let appState: AppState
    private let target: PromptTarget
    private let initialDraft: String?

    private let textView = UITextView()
    private let chipScroll = UIScrollView()

    init(appState: AppState, target: PromptTarget, initialDraft: String? = nil) {
        self.appState = appState
        self.target = target
        self.initialDraft = initialDraft
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = target.displayName
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "保存",
            style: .prominent,
            target: self,
            action: #selector(saveTapped)
        )

        setupLayout()
        textView.text = initialDraft ?? appState.promptTemplate(for: target)
    }

    private func setupLayout() {
        chipScroll.showsHorizontalScrollIndicator = false
        chipScroll.translatesAutoresizingMaskIntoConstraints = false

        let chipStack = UIStackView()
        chipStack.axis = .horizontal
        chipStack.spacing = 8
        chipStack.translatesAutoresizingMaskIntoConstraints = false
        chipScroll.addSubview(chipStack)

        for placeholder in target.availablePlaceholders {
            var config = UIButton.Configuration.tinted()
            config.title = placeholder
            config.cornerStyle = .capsule
            config.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
                return out
            }
            let chip = UIButton(configuration: config)
            chip.addAction(UIAction { [weak self] _ in
                self?.insertPlaceholder(placeholder)
            }, for: .touchUpInside)
            chipStack.addArrangedSubview(chip)
        }

        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false

        textView.backgroundColor = .clear
        textView.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        textView.textColor = .label
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
        textView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(textView)

        var presetConfig = UIButton.Configuration.tinted()
        presetConfig.title = "存为预设"
        presetConfig.cornerStyle = .capsule
        let savePresetButton = UIButton(configuration: presetConfig)
        savePresetButton.addTarget(self, action: #selector(saveAsPresetTapped), for: .touchUpInside)

        var resetConfig = UIButton.Configuration.tinted()
        resetConfig.title = "恢复默认"
        resetConfig.baseForegroundColor = .systemRed
        resetConfig.baseBackgroundColor = .systemRed
        resetConfig.cornerStyle = .capsule
        let resetButton = UIButton(configuration: resetConfig)
        resetButton.addTarget(self, action: #selector(resetTapped), for: .touchUpInside)

        let actionStack = UIStackView(arrangedSubviews: [savePresetButton, resetButton])
        actionStack.axis = .horizontal
        actionStack.spacing = 10
        actionStack.distribution = .fillEqually
        actionStack.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(chipScroll)
        view.addSubview(card)
        view.addSubview(actionStack)

        NSLayoutConstraint.activate([
            chipScroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            chipScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            chipScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            chipScroll.heightAnchor.constraint(equalToConstant: 32),

            chipStack.topAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.topAnchor),
            chipStack.bottomAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.bottomAnchor),
            chipStack.leadingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.leadingAnchor),
            chipStack.trailingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.trailingAnchor),
            chipStack.heightAnchor.constraint(equalTo: chipScroll.frameLayoutGuide.heightAnchor),

            card.topAnchor.constraint(equalTo: chipScroll.bottomAnchor, constant: 10),
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            card.bottomAnchor.constraint(equalTo: actionStack.topAnchor, constant: -12),

            textView.topAnchor.constraint(equalTo: card.topAnchor),
            textView.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: card.trailingAnchor),

            actionStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            actionStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            actionStack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
            actionStack.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    private func insertPlaceholder(_ token: String) {
        UISelectionFeedbackGenerator().selectionChanged()
        textView.insertText(token)
    }

    @objc private func saveTapped() {
        appState.savePrompt(textView.text ?? "", for: target)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        navigationController?.popViewController(animated: true)
    }

    @objc private func saveAsPresetTapped() {
        let body = (textView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let alert = UIAlertController(title: "保存提示词预设", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "例如：简洁口语 / 商务书面"
        }
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            guard let self, let name = alert.textFields?.first?.text, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            self.appState.savePromptPreset(name: name, target: self.target, body: body)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func resetTapped() {
        let alert = UIAlertController(title: "恢复默认提示词？", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "恢复默认", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.appState.resetPrompt(for: self.target)
            self.textView.text = self.target.defaultTemplate
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }
}
