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
            style: .prominent,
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
        cell.accessibilityIdentifier = nil
        cell.accessibilityTraits.remove(.selected)

        switch sec {
        case .preferences:
            switch indexPath.row {
            case 0:
                var config = cell.defaultContentConfiguration()
                config.text = "默认引擎"
                cell.contentConfiguration = config
                cell.accessoryView = makePopUpButton(
                    label: "默认引擎",
                    actions: TranslationEngine.allCases.map { engine in
                        UIAction(title: engine.displayName, state: engine == appState.defaultEngine ? .on : .off) { [weak self] _ in
                            self?.appState.defaultEngine = engine
                        }
                    }
                )
            case 1:
                var config = cell.defaultContentConfiguration()
                config.text = "默认语气"
                cell.contentConfiguration = config
                cell.accessoryView = makePopUpButton(
                    label: "默认语气",
                    actions: TranslationTone.allCases.map { tone in
                        UIAction(title: tone.displayName, state: tone == appState.selectedTone ? .on : .off) { [weak self] _ in
                            self?.appState.selectedTone = tone
                        }
                    }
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
                if appState.activeModelProfile?.id == profile.id {
                    config.image = UIImage(systemName: "checkmark")
                    cell.accessibilityTraits.insert(.selected)
                }
                cell.contentConfiguration = config
                cell.selectionStyle = .default
                cell.accessoryType = .detailButton
            } else {
                var config = cell.defaultContentConfiguration()
                config.text = "添加模型"
                config.textProperties.color = view.tintColor
                config.image = UIImage(systemName: "plus.circle.fill")
                config.imageProperties.tintColor = view.tintColor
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
                var config = UIListContentConfiguration.valueCell()
                config.text = "Apple 智能"
                config.secondaryText = appState.appleIntelligenceAvailability.settingsStatusText
                cell.contentConfiguration = config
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

    override func tableView(_ tableView: UITableView, accessoryButtonTappedForRowWith indexPath: IndexPath) {
        guard Section(rawValue: indexPath.section) == .customModels,
              appState.modelProfiles.indices.contains(indexPath.row) else { return }
        pushModelEditor(editing: appState.modelProfiles[indexPath.row])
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
        apiKey = keyField.text ?? ""
        let wasEnabled = saveItem.isEnabled
        updateSaveEnabled()
        if wasEnabled != saveItem.isEnabled {
            tableView.reloadSections(IndexSet(integer: 1), with: .none)
        }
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
        case 0: 5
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
            case 3: return makeFieldCell(title: "模型", field: modelField)
            default: return makeFieldCell(title: "访问密钥", field: keyField, trailing: revealButton)
            }
        }

        if indexPath.section == 1 {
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
            runConnectionTest()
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
