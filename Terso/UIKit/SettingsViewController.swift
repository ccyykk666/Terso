import SwiftUI
import UIKit

@MainActor
private func makePopUpButton(label: String, actions: [UIAction]) -> UIButton {
    let button = UIButton(configuration: .plain())
    button.accessibilityLabel = label
    button.showsMenuAsPrimaryAction = true
    button.changesSelectionAsPrimaryAction = true
    button.menu = UIMenu(options: .singleSelection, children: actions)
    button.sizeToFit()
    return button
}

/// Native UIKit insetGrouped Settings screen with zero footers.
/// Features official OAuth web sign-in (ChatGPT, OpenRouter) with live model fetching & connection diagnostics,
/// reasoning effort selection, automatic 3-engine routing settings, currency rates, and manual API keys.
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
            case .aiAccounts: "AI 账号"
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
        case chatGPTModel
        case chatGPTTest
        case openRouter
        case openRouterTextModel
        case openRouterVisionModel
        case openRouterTest
        case manualAPIKeys
    }

    private enum EngineRow {
        case autoOrder
        case preferredAI
        case reasoningEffort
        case aiTimeout
        case appleIntelligence
        case usageNote
        case lastAIStatus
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
        if appState.chatGPTState.isConnected {
            if appState.chatGPTMissingPlanScope {
                rows.append(.chatGPTReconsent)
            }
            rows.append(.chatGPTModel)
            rows.append(.chatGPTTest)
        }
        rows.append(.openRouter)
        if appState.openRouterState.isConnected {
            rows.append(.openRouterTextModel)
            rows.append(.openRouterVisionModel)
            rows.append(.openRouterTest)
        }
        rows.append(.manualAPIKeys)
        return rows
    }

    private var engineRows: [EngineRow] {
        var rows: [EngineRow] = [.autoOrder]
        if appState.availableAIChannels.count >= 2 {
            rows.append(.preferredAI)
        }
        rows.append(.reasoningEffort)
        rows.append(.aiTimeout)
        rows.append(.appleIntelligence)
        rows.append(.usageNote)
        if let summary = appState.lastAIErrorSummary, !summary.isEmpty {
            rows.append(.lastAIStatus)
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

    private func makeIconBadge(symbol: String, background: UIColor) -> UIImage? {
        let size = CGSize(width: 28, height: 28)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            let rect = CGRect(origin: .zero, size: size)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 7)
            background.setFill()
            path.fill()
            let config = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            if let img = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                let drawRect = CGRect(
                    x: (size.width - img.size.width) / 2,
                    y: (size.height - img.size.height) / 2,
                    width: img.size.width,
                    height: img.size.height
                )
                img.draw(in: drawRect)
            }
        }
    }

    private func configureAccountCell(_ cell: UITableViewCell, row: AccountRow) {
        switch row {
        case .chatGPT:
            var config = cell.defaultContentConfiguration()
            config.image = makeIconBadge(symbol: "sparkles", background: UIColor(red: 16/255, green: 163/255, blue: 127/255, alpha: 1))
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "terso.chatGPTAuthRow"

            switch appState.chatGPTState {
            case .disconnected:
                config.text = "使用 ChatGPT 登录"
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
                    config.secondaryText = "未开启套餐共享权限"
                    config.secondaryTextProperties.color = TersoTheme.uiWarning
                } else {
                    config.secondaryText = "● \(subtitle ?? "已登录")"
                    config.secondaryTextProperties.color = TersoTheme.uiTagPositiveText
                }
                cell.accessoryType = .disclosureIndicator
            case .expired:
                config.text = "ChatGPT"
                config.secondaryText = "登录已过期"
                config.secondaryTextProperties.color = TersoTheme.uiWarning
                cell.accessoryView = makeActionLabel("登录")
            }
            cell.contentConfiguration = config

        case .chatGPTReconsent:
            var config = cell.defaultContentConfiguration()
            config.text = "重新授权开启套餐共享"
            config.textProperties.color = TersoTheme.uiWarning
            cell.contentConfiguration = config
            cell.selectionStyle = .default

        case .chatGPTModel:
            var config = cell.defaultContentConfiguration()
            config.text = "ChatGPT 模型"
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
            cell.accessoryView = makePopUpButton(label: "ChatGPT 模型", actions: actions)

        case .chatGPTTest:
            configureConnectionTestCell(
                cell,
                title: "测试 ChatGPT 连接",
                result: appState.chatGPTConnectionTest
            )

        case .openRouter:
            var config = cell.defaultContentConfiguration()
            config.image = makeIconBadge(symbol: "wand.and.stars", background: TersoTheme.uiAccent)
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "terso.openRouterAuthRow"

            switch appState.openRouterState {
            case .disconnected:
                config.text = "登录 OpenRouter"
                config.secondaryText = "一键网页授权 · 可用 GPT-6 / Gemini / DeepSeek / Claude"
                config.secondaryTextProperties.color = .secondaryLabel
                config.secondaryTextProperties.font = .preferredFont(forTextStyle: .caption1)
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
                config.secondaryText = "登录已过期"
                config.secondaryTextProperties.color = TersoTheme.uiWarning
                cell.accessoryView = makeActionLabel("登录")
            }
            cell.contentConfiguration = config

        case .openRouterTextModel:
            var config = cell.defaultContentConfiguration()
            config.text = "文字模型"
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
            cell.accessoryView = makePopUpButton(label: "文字模型", actions: actions)

        case .openRouterVisionModel:
            var config = cell.defaultContentConfiguration()
            config.text = "识图模型"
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
            cell.accessoryView = makePopUpButton(label: "识图模型", actions: actions)

        case .openRouterTest:
            configureConnectionTestCell(
                cell,
                title: "测试 OpenRouter 连接",
                result: appState.openRouterConnectionTest
            )

        case .manualAPIKeys:
            var config = UIListContentConfiguration.valueCell()
            config.text = "手动配置 API 密钥"
            config.secondaryText = appState.activeModelProfile?.name ?? "未配置"
            cell.contentConfiguration = config
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "terso.manualAPIKeysRow"
        }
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

    private func configureConnectionTestCell(_ cell: UITableViewCell, title: String, result: ConnectionTestResult) {
        cell.selectionStyle = result == .testing ? .none : .default
        var config = UIListContentConfiguration.valueCell()
        config.text = result == .testing ? "测试中…" : title
        config.textProperties.color = result == .testing ? .tertiaryLabel : view.tintColor
        switch result {
        case .idle:
            break
        case .testing:
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            cell.accessoryView = spinner
        case .success(let ms):
            config.secondaryText = "连接成功 · \(ms) ms"
            config.secondaryTextProperties.color = TersoTheme.uiTagPositiveText
        case .failure(let message):
            config.prefersSideBySideTextAndSecondaryText = false
            config.secondaryText = message
            config.secondaryTextProperties.numberOfLines = 0
            config.secondaryTextProperties.color = .systemRed
        }
        cell.contentConfiguration = config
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
        case .autoOrder:
            var config = UIListContentConfiguration.valueCell()
            config.text = "自动顺序"
            config.secondaryText = "AI › Apple 智能 › 系统翻译"
            cell.contentConfiguration = config

        case .preferredAI:
            var config = cell.defaultContentConfiguration()
            config.text = "优先 AI"
            cell.contentConfiguration = config
            let channels = appState.availableAIChannels
            cell.accessoryView = makePopUpButton(
                label: "优先 AI",
                actions: channels.map { channel in
                    let title: String
                    if channel == .manualProfile, let name = appState.activeModelProfile?.name {
                        title = name
                    } else {
                        title = channel.displayName
                    }
                    return UIAction(title: title, state: channel == appState.preferredAIChannel ? .on : .off) { [weak self] _ in
                        self?.appState.preferredAIChannel = channel
                    }
                }
            )

        case .reasoningEffort:
            var config = cell.defaultContentConfiguration()
            config.text = "思考强度"
            cell.contentConfiguration = config
            cell.accessibilityIdentifier = "terso.reasoningEffortRow"
            cell.accessoryView = makePopUpButton(
                label: "思考强度",
                actions: ReasoningEffort.allCases.map { effort in
                    UIAction(title: effort.displayName, state: effort == appState.reasoningEffort ? .on : .off) { [weak self] _ in
                        self?.appState.reasoningEffort = effort
                    }
                }
            )

        case .aiTimeout:
            var config = cell.defaultContentConfiguration()
            config.text = "AI 超时切换"
            cell.contentConfiguration = config
            cell.accessoryView = makePopUpButton(
                label: "AI 超时切换",
                actions: AITimeoutOption.allCases.map { option in
                    UIAction(
                        title: option.displayName,
                        state: abs(option.rawValue - appState.aiTimeoutSeconds) < 0.05 ? .on : .off
                    ) { [weak self] _ in
                        self?.appState.aiTimeoutSeconds = option.rawValue
                    }
                }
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

        case .lastAIStatus:
            var config = cell.defaultContentConfiguration()
            config.text = "最近 AI 回退原因"
            config.secondaryText = appState.lastAIErrorSummary
            config.secondaryTextProperties.numberOfLines = 0
            config.secondaryTextProperties.color = .systemRed
            cell.contentConfiguration = config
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
            case .chatGPTTest:
                appState.testChatGPTConnection()
            case .openRouter:
                handleOpenRouterTapped()
            case .openRouterTest:
                appState.testOpenRouterConnection()
            case .manualAPIKeys:
                pushManualModels()
            case .chatGPTModel, .openRouterTextModel, .openRouterVisionModel:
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
        title = "手动配置 API 密钥"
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
                cell.contentConfiguration = config
                cell.selectionStyle = .none
                cell.accessoryView = makePopUpButton(label: "预设", actions: ModelPreset.allCases.map { item in
                    UIAction(title: item.displayName, state: item == preset ? .on : .off) { [weak self] _ in
                        self?.applyPreset(item)
                    }
                })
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
        label.sizeToFit()
        field.leftView = label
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
