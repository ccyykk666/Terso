import SwiftUI
import UIKit

/// Native UIKit Settings screen (`UITableViewController(style: .insetGrouped)`).
/// Strictly follows `copy-v2.md` & `design-v2-declutter.md`:
/// - ZERO section footers anywhere.
/// - Native UIKit pickers (`UIMenu` pop-up buttons), `UISwitch`es, swipe-to-delete model profiles.
/// - Standalone last section hosting `MadeWithAirBuild()` via `UIHostingConfiguration`.
final class SettingsViewController: UITableViewController, UIAdaptivePresentationControllerDelegate {
    private enum Section: Int, CaseIterable {
        case preferences = 0
        case customModels = 1
        case system = 2
        case dataAndAbout = 3
        case credit = 4

        var title: String? {
            switch self {
            case .preferences: "偏好"
            case .customModels: "自定义模型"
            case .system: "系统"
            case .dataAndAbout: "数据与关于"
            case .credit: nil
            }
        }
    }

    private let appState: AppState
    private let observer = StateObserver()
    private var didAutoPushAddModel = false

    private var appVersionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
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
            style: .done,
            target: self,
            action: #selector(doneTapped)
        )

        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "DefaultCell")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "CreditCell")

        appState.refreshAppleIntelligenceAvailability()
        bindState()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if appState.shouldOpenAddModelInSettings, !didAutoPushAddModel {
            didAutoPushAddModel = true
            appState.shouldOpenAddModelInSettings = false
            pushModelEditor(editing: nil)
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        appState.isSettingsPresented = false
    }

    private func bindState() {
        observer.start { [weak self] in
            guard let self else { return }
            _ = self.appState.defaultEngine
            _ = self.appState.selectedTone
            _ = self.appState.includeUsageNote
            _ = self.appState.autoSwitchKeyboard
            _ = self.appState.modelProfiles
            _ = self.appState.activeModelProfileID
            _ = self.appState.appleIntelligenceAvailability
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

    private func pushModelEditor(editing profile: ModelProfile?) {
        let editor = ModelConfigEditorViewController(appState: appState, editingProfile: profile)
        navigationController?.pushViewController(editor, animated: true)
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
        case .preferences:
            return 3
        case .customModels:
            return appState.modelProfiles.count + 1
        case .system:
            #if DEBUG
            return 4
            #else
            return 3
            #endif
        case .dataAndAbout:
            return 3
        case .credit:
            return 1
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
        cell.tintColor = TersoTheme.uiCobalt

        switch sec {
        case .preferences:
            switch indexPath.row {
            case 0:
                var config = cell.defaultContentConfiguration()
                config.text = "默认引擎"
                cell.contentConfiguration = config
                cell.accessoryView = makePopUpButton(
                    title: appState.defaultEngine.displayName,
                    menu: UIMenu(children: TranslationEngine.allCases.map { engine in
                        UIAction(title: engine.displayName, state: engine == appState.defaultEngine ? .on : .off) { [weak self] _ in
                            self?.appState.defaultEngine = engine
                        }
                    })
                )
            case 1:
                var config = cell.defaultContentConfiguration()
                config.text = "默认语气"
                cell.contentConfiguration = config
                cell.accessoryView = makePopUpButton(
                    title: appState.selectedTone.displayName,
                    menu: UIMenu(children: TranslationTone.allCases.map { tone in
                        UIAction(title: tone.displayName, state: tone == appState.selectedTone ? .on : .off) { [weak self] _ in
                            self?.appState.selectedTone = tone
                        }
                    })
                )
            default:
                var config = cell.defaultContentConfiguration()
                config.text = "表达说明"
                cell.contentConfiguration = config
                let toggle = UISwitch()
                toggle.isOn = appState.includeUsageNote
                toggle.addTarget(self, action: #selector(usageNoteSwitchChanged(_:)), for: .valueChanged)
                cell.accessoryView = toggle
            }

        case .customModels:
            if indexPath.row < appState.modelProfiles.count {
                let profile = appState.modelProfiles[indexPath.row]
                var config = cell.defaultContentConfiguration()
                config.text = profile.name
                config.secondaryText = profile.subtitle
                config.secondaryTextProperties.color = .secondaryLabel
                config.secondaryTextProperties.font = .preferredFont(forTextStyle: .caption1)
                cell.contentConfiguration = config
                cell.selectionStyle = .default

                let isActive = appState.activeModelProfile?.id == profile.id
                cell.accessoryView = makeModelAccessoryView(profile: profile, isActive: isActive)
            } else {
                var config = cell.defaultContentConfiguration()
                config.text = "添加模型"
                config.textProperties.color = TersoTheme.uiCobalt
                config.image = UIImage(systemName: "plus.circle.fill")
                config.imageProperties.tintColor = TersoTheme.uiCobalt
                cell.contentConfiguration = config
                cell.selectionStyle = .default
                cell.accessibilityIdentifier = "terso.addModelProfileButton"
            }

        case .system:
            switch indexPath.row {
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
                config.text = "Apple 智能"
                cell.contentConfiguration = config
                cell.accessoryView = makeStatusAccessory(
                    text: appState.appleIntelligenceAvailability.settingsStatusText,
                    dotColor: appState.appleIntelligenceAvailability.isAvailable ? TersoTheme.uiEngineAppleAI : .tertiaryLabel,
                    textColor: appState.appleIntelligenceAvailability.isAvailable ? TersoTheme.uiEngineAppleAI : .secondaryLabel
                )
            case 2:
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

        case .dataAndAbout:
            switch indexPath.row {
            case 0:
                var config = cell.defaultContentConfiguration()
                config.text = "清空历史"
                config.textProperties.color = TersoTheme.uiDanger
                cell.contentConfiguration = config
                cell.selectionStyle = .default
            case 1:
                var config = cell.defaultContentConfiguration()
                config.text = "意见反馈"
                cell.contentConfiguration = config
                cell.accessoryType = .disclosureIndicator
                cell.selectionStyle = .default
            default:
                var config = cell.defaultContentConfiguration()
                config.text = "版本"
                cell.contentConfiguration = config
                let label = UILabel()
                label.text = appVersionText
                label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
                label.textColor = .secondaryLabel
                label.sizeToFit()
                cell.accessoryView = label
            }

        case .credit:
            break
        }

        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let sec = Section(rawValue: indexPath.section) else { return }

        switch sec {
        case .customModels:
            if indexPath.row < appState.modelProfiles.count {
                appState.selectModelProfile(appState.modelProfiles[indexPath.row])
            } else {
                pushModelEditor(editing: nil)
            }
        case .system:
            if indexPath.row == 2 {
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

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        Section(rawValue: indexPath.section) == .customModels && indexPath.row < appState.modelProfiles.count
    }

    override func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        guard editingStyle == .delete,
              Section(rawValue: indexPath.section) == .customModels,
              indexPath.row < appState.modelProfiles.count
        else { return }
        appState.deleteModelProfile(appState.modelProfiles[indexPath.row])
    }

    // MARK: - Accessory Builders & Actions

    private func makePopUpButton(title: String, menu: UIMenu) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.title = title
        config.image = UIImage(
            systemName: "chevron.up.chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        )
        config.imagePlacement = .trailing
        config.imagePadding = 4
        config.baseForegroundColor = .secondaryLabel
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 0)
        let button = UIButton(configuration: config)
        button.showsMenuAsPrimaryAction = true
        button.menu = menu
        button.sizeToFit()
        return button
    }

    private func makeModelAccessoryView(profile: ModelProfile, isActive: Bool) -> UIView {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 10

        if isActive {
            let check = UIImageView(image: UIImage(
                systemName: "checkmark",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            ))
            check.tintColor = TersoTheme.uiCobalt
            stack.addArrangedSubview(check)
        }

        var editConfig = UIButton.Configuration.plain()
        editConfig.image = UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        editConfig.baseForegroundColor = .tertiaryLabel
        editConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 2)
        let editButton = UIButton(configuration: editConfig, primaryAction: UIAction { [weak self] _ in
            self?.pushModelEditor(editing: profile)
        })
        editButton.accessibilityLabel = "编辑\(profile.name)"
        stack.addArrangedSubview(editButton)

        stack.frame = CGRect(origin: .zero, size: stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize))
        return stack
    }

    private func makeStatusAccessory(text: String, dotColor: UIColor, textColor: UIColor) -> UIView {
        let dot = UIView()
        dot.backgroundColor = dotColor
        dot.layer.cornerRadius = 3.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
        ])

        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = textColor

        let stack = UIStackView(arrangedSubviews: [dot, label])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.frame = CGRect(origin: .zero, size: stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize))
        return stack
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

// MARK: - Native UIKit Model Configuration Editor (Zero Footers)

final class ModelConfigEditorViewController: UITableViewController {
    private let appState: AppState
    private let editingProfile: ModelProfile?

    private var preset: ModelPreset
    private var name: String
    private var baseURL: String
    private var modelName: String
    private var apiKey: String
    private var revealKey = false
    private var testResult: ConnectionTestResult = .idle
    private var saveError: String?

    private let nameField = UITextField()
    private let urlField = UITextField()
    private let modelField = UITextField()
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
            self.apiKey = appState.keychain.loadKey(for: profile.id) ?? ""
        } else {
            self.preset = .deepSeek
            self.name = ModelPreset.deepSeek.defaultProfileName
            self.baseURL = ModelPreset.deepSeek.defaultBaseURL
            self.modelName = ModelPreset.deepSeek.defaultModelName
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

    override func viewDidLoad() {
        super.viewDidLoad()
        title = editingProfile == nil ? "添加模型" : "编辑模型"
        navigationItem.largeTitleDisplayMode = .never
        tableView.keyboardDismissMode = .interactive

        saveItem = UIBarButtonItem(title: "保存", style: .done, target: self, action: #selector(saveTapped))
        saveItem.accessibilityIdentifier = "terso.saveModelButton"
        navigationItem.rightBarButtonItem = saveItem

        configureFields()
        setupPresetHeader()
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

        modelField.placeholder = "gpt-4o-mini"
        modelField.text = modelName
        modelField.textAlignment = .right
        modelField.autocapitalizationType = .none
        modelField.autocorrectionType = .no
        modelField.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        modelField.accessibilityIdentifier = "terso.modelIDField"
        modelField.addTarget(self, action: #selector(fieldsChanged), for: .editingChanged)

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

    private func setupPresetHeader() {
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 52))
        scroll.showsHorizontalScrollIndicator = false

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.heightAnchor.constraint(equalToConstant: 32),
        ])

        for item in ModelPreset.allCases {
            let selected = item == preset
            var config = UIButton.Configuration.filled()
            var attr = AttributedString(item.displayName)
            attr.font = .preferredFont(forTextStyle: .footnote).withWeight(.semibold)
            config.attributedTitle = attr
            config.baseForegroundColor = selected ? .white : .label
            config.baseBackgroundColor = selected ? TersoTheme.uiCobalt : TersoTheme.uiCardSurface
            config.cornerStyle = .capsule
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 11, bottom: 6, trailing: 11)

            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                self?.applyPreset(item)
            })
            stack.addArrangedSubview(button)
        }

        tableView.tableHeaderView = scroll
    }

    private func applyPreset(_ newPreset: ModelPreset) {
        preset = newPreset
        testResult = .idle
        if newPreset != .custom {
            baseURL = newPreset.defaultBaseURL
            modelName = newPreset.defaultModelName
            urlField.text = baseURL
            modelField.text = modelName
            if editingProfile == nil {
                name = newPreset.defaultProfileName
                nameField.text = name
            }
        }
        setupPresetHeader()
        updateSaveEnabled()
        tableView.reloadSections(IndexSet(integer: 1), with: .none)
    }

    private func updateRevealButton() {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: revealKey ? "eye.slash" : "eye")
        config.baseForegroundColor = .secondaryLabel
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 0)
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
        apiKey = keyField.text ?? ""
        updateSaveEnabled()
    }

    @objc private func toggleRevealKey() {
        revealKey.toggle()
        keyField.isSecureTextEntry = !revealKey
        updateRevealButton()
    }

    @objc private func saveTapped() {
        let profile = ModelProfile(
            id: editingProfile?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            preset: preset,
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            modelName: modelName.trimmingCharacters(in: .whitespacesAndNewlines),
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

    // MARK: - Table Data Source

    override func numberOfSections(in tableView: UITableView) -> Int {
        var count = 2 // Fields + Test Connection
        if saveError != nil { count += 1 }
        if editingProfile != nil { count += 1 }
        return count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: 4
        default: 1
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            switch indexPath.row {
            case 0: return makeFieldCell(title: "名称", field: nameField)
            case 1: return makeFieldCell(title: "接口地址", field: urlField)
            case 2: return makeFieldCell(title: "模型", field: modelField)
            default: return makeFieldCell(title: "访问密钥", field: keyField, trailing: revealButton)
            }
        }

        if indexPath.section == 1 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = (canSave && testResult != .testing) ? .default : .none
            cell.accessibilityIdentifier = "terso.testConnectionButton"

            let titleLabel = UILabel()
            titleLabel.text = testResult == .testing ? "测试中…" : "测试连接"
            titleLabel.textColor = (canSave && testResult != .testing) ? TersoTheme.uiCobalt : .tertiaryLabel
            titleLabel.font = .preferredFont(forTextStyle: .body)
            titleLabel.setContentHuggingPriority(.required, for: .horizontal)

            let stack = UIStackView(arrangedSubviews: [titleLabel, UIView()])
            stack.axis = .horizontal
            stack.alignment = .center
            stack.spacing = 10
            stack.translatesAutoresizingMaskIntoConstraints = false

            switch testResult {
            case .idle:
                break
            case .testing:
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                stack.addArrangedSubview(spinner)
            case .success(let ms):
                let dot = UIView()
                dot.backgroundColor = TersoTheme.uiEngineSystem
                dot.layer.cornerRadius = 3.5
                dot.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    dot.widthAnchor.constraint(equalToConstant: 7),
                    dot.heightAnchor.constraint(equalToConstant: 7),
                ])
                let label = UILabel()
                label.text = "连接成功 · \(ms) ms"
                label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
                label.textColor = TersoTheme.uiEngineSystem
                stack.addArrangedSubview(dot)
                stack.addArrangedSubview(label)
            case .failure(let message):
                let label = UILabel()
                label.text = message
                label.font = .preferredFont(forTextStyle: .footnote)
                label.textColor = TersoTheme.uiDanger
                label.textAlignment = .right
                label.numberOfLines = 0
                stack.addArrangedSubview(label)
            }

            cell.contentView.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 12),
                stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -12),
                stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            ])
            return cell
        }

        if let saveError, indexPath.section == 2 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            var config = cell.defaultContentConfiguration()
            config.text = saveError
            config.textProperties.color = TersoTheme.uiDanger
            config.textProperties.font = .preferredFont(forTextStyle: .footnote)
            cell.contentConfiguration = config
            return cell
        }

        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var config = cell.defaultContentConfiguration()
        config.text = "删除"
        config.textProperties.color = TersoTheme.uiDanger
        cell.contentConfiguration = config
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 1 {
            runConnectionTest()
        } else if let editingProfile, indexPath.section == numberOfSections(in: tableView) - 1 {
            appState.deleteModelProfile(editingProfile)
            navigationController?.popViewController(animated: true)
        }
    }

    private func makeFieldCell(title: String, field: UITextField, trailing: UIView? = nil) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none

        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var arranged: [UIView] = [titleLabel, field]
        if let trailing {
            trailing.setContentHuggingPriority(.required, for: .horizontal)
            arranged.append(trailing)
        }
        let stack = UIStackView(arrangedSubviews: arranged)
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 11),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -11),
            stack.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            stack.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
        ])
        return cell
    }
}
