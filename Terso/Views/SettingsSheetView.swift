import SwiftUI

struct SettingsSheetView: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var navigationPath = NavigationPath()
    @State private var showClearHistoryConfirm = false
    @State private var showFeedbackSheet = false

    private enum Route: Hashable {
        case addModel
        case editModel(ModelProfile)
    }

    private var appVersionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            Form {
                // Section 1: 翻译偏好
                Section {
                    Picker("默认引擎", selection: $appState.defaultEngine) {
                        ForEach(TranslationEngine.allCases) { engine in
                            Text(engine.displayName).tag(engine)
                        }
                    }

                    Picker("自定义模型语气", selection: $appState.selectedTone) {
                        ForEach(TranslationTone.allCases) { tone in
                            Text(tone.displayName).tag(tone)
                        }
                    }

                    Toggle("附带表达说明", isOn: $appState.includeUsageNote)
                } header: {
                    Text("翻译偏好")
                } footer: {
                    Text("使用自定义模型翻译时，附带一句地道用法提示。")
                }

                // Section 2: 自定义模型
                Section {
                    ForEach(appState.modelProfiles) { profile in
                        HStack(spacing: 12) {
                            Button {
                                appState.selectModelProfile(profile)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(profile.name)
                                            .foregroundStyle(.primary)
                                        Text(profile.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if appState.activeModelProfile?.id == profile.id {
                                        Image(systemName: "checkmark")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(TersoTheme.cobalt)
                                    }
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)

                            Button {
                                navigationPath.append(Route.editModel(profile))
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color(.tertiaryLabel))
                                    .frame(width: 28, height: 32)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("编辑\(profile.name)")
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                appState.deleteModelProfile(profile)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }

                    Button {
                        navigationPath.append(Route.addModel)
                    } label: {
                        Label("添加模型配置", systemImage: "plus.circle.fill")
                            .foregroundStyle(TersoTheme.cobalt)
                    }
                    .accessibilityIdentifier("terso.addModelProfileButton")
                } header: {
                    Text("自定义模型")
                } footer: {
                    Text("直连你自己的模型接口，密钥仅加密保存在本机钥匙串。")
                }

                // Section 3: 键盘与系统引擎
                Section {
                    Toggle("自动切键盘", isOn: $appState.autoSwitchKeyboard)
                        .accessibilityIdentifier("terso.autoSwitchKeyboardToggle")

                    HStack {
                        Text("Apple 智能")
                        Spacer()
                        HStack(spacing: 6) {
                            Circle()
                                .fill(appState.appleIntelligenceAvailability.isAvailable ? TersoTheme.engineAppleAI : Color(.tertiaryLabel))
                                .frame(width: 7, height: 7)
                            Text(appState.appleIntelligenceAvailability.settingsStatusText)
                                .foregroundStyle(appState.appleIntelligenceAvailability.isAvailable ? TersoTheme.engineAppleAI : .secondary)
                        }
                    }

                    Button {
                        appState.openSystemSettings()
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text("系统离线语言包")
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color(.tertiaryLabel))
                            }
                            Text("前往系统「设置 › 通用 › 翻译」管理离线语言包。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)

                    #if DEBUG
                    Toggle("模拟器演示输出（仅调试）", isOn: $appState.debugFixtureEnabled)
                        .accessibilityIdentifier("terso.debugFixtureToggle")
                    #endif
                } header: {
                    Text("键盘与系统引擎")
                } footer: {
                    Text("切换源语言时，自动弹出对应语种键盘，无需提前在系统设置里添加。")
                }

                // Section 4: 数据与隐私
                Section {
                    Button(role: .destructive) {
                        showClearHistoryConfirm = true
                    } label: {
                        Text("清空翻译历史")
                    }
                } header: {
                    Text("数据与隐私")
                } footer: {
                    Text("Terso 为纯本机应用，无需登录；记录、收藏与密钥均保存在你的设备上。")
                }

                // Section 5: 关于 Terso
                Section("关于 Terso") {
                    Button {
                        showFeedbackSheet = true
                    } label: {
                        HStack {
                            Text("意见反馈")
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(.tertiaryLabel))
                        }
                    }
                    .buttonStyle(.plain)

                    HStack {
                        Text("版本")
                        Spacer()
                        Text(appVersionText)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }

                // Section 6: Made with AirBuild (its own last section)
                Section {
                    MadeWithAirBuild()
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .addModel:
                    ModelConfigEditorView(appState: appState, editingProfile: nil)
                case .editModel(let profile):
                    ModelConfigEditorView(appState: appState, editingProfile: profile)
                }
            }
            .onAppear {
                appState.refreshAppleIntelligenceAvailability()
                if appState.shouldOpenAddModelInSettings {
                    appState.shouldOpenAddModelInSettings = false
                    navigationPath.append(Route.addModel)
                }
            }
            .alert("清空全部翻译历史？", isPresented: $showClearHistoryConfirm) {
                Button("清空历史", role: .destructive) {
                    appState.clearUnfavoritedHistory()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("未收藏的翻译记录将被移除，已收藏的词句会保留。此操作无法撤销。")
            }
            .sheet(isPresented: $showFeedbackSheet) {
                FeedbackView()
            }
        }
        .presentationDetents([.large])
    }
}

struct ModelConfigEditorView: View {
    @Bindable var appState: AppState
    let editingProfile: ModelProfile?

    @Environment(\.dismiss) private var dismiss

    @State private var preset: ModelPreset
    @State private var name: String
    @State private var baseURL: String
    @State private var modelName: String
    @State private var apiKey: String
    @State private var revealKey = false
    @State private var testResult: ConnectionTestResult = .idle
    @State private var saveError: String?

    init(appState: AppState, editingProfile: ModelProfile?) {
        self.appState = appState
        self.editingProfile = editingProfile
        if let profile = editingProfile {
            _preset = State(initialValue: profile.preset)
            _name = State(initialValue: profile.name)
            _baseURL = State(initialValue: profile.baseURL)
            _modelName = State(initialValue: profile.modelName)
            _apiKey = State(initialValue: appState.keychain.loadKey(for: profile.id) ?? "")
        } else {
            _preset = State(initialValue: .deepSeek)
            _name = State(initialValue: ModelPreset.deepSeek.defaultProfileName)
            _baseURL = State(initialValue: ModelPreset.deepSeek.defaultBaseURL)
            _modelName = State(initialValue: ModelPreset.deepSeek.defaultModelName)
            _apiKey = State(initialValue: "")
        }
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Form {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ModelPreset.allCases) { item in
                            let selected = preset == item
                            Button {
                                applyPreset(item)
                            } label: {
                                Text(item.displayName)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(selected ? .white : .primary)
                                    .padding(.horizontal, 14)
                                    .frame(height: 32)
                                    .background(Capsule().fill(selected ? TersoTheme.cobalt : TersoTheme.nestedSurface))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

            Section {
                LabeledContent("配置名称") {
                    TextField("例如：常用模型", text: $name)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("terso.modelNameField")
                }

                LabeledContent("接口地址") {
                    TextField("https://api.openai.com/v1", text: $baseURL)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.callout.monospaced())
                        .accessibilityIdentifier("terso.modelURLField")
                }

                LabeledContent("模型名称") {
                    TextField("例如：gpt-4o-mini", text: $modelName)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.callout.monospaced())
                        .accessibilityIdentifier("terso.modelIDField")
                }

                HStack {
                    Text("访问密钥")
                    Spacer(minLength: 12)
                    Group {
                        if revealKey {
                            TextField("粘贴访问密钥", text: $apiKey)
                        } else {
                            SecureField("粘贴访问密钥", text: $apiKey)
                                .textContentType(.oneTimeCode)
                        }
                    }
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.callout.monospaced())
                    .accessibilityIdentifier("terso.modelKeyField")

                    Button {
                        revealKey.toggle()
                    } label: {
                        Image(systemName: revealKey ? "eye.slash" : "eye")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(revealKey ? "隐藏" : "显示")
                }
            } footer: {
                Text("访问密钥仅保存在本机钥匙串，不会上传到任何第三方服务器。")
            }

            Section {
                HStack {
                    Button {
                        runConnectionTest()
                    } label: {
                        Text(testResult == .testing ? "正在测试…" : "测试连接")
                            .foregroundStyle(TersoTheme.cobalt)
                    }
                    .disabled(testResult == .testing || !canSave)
                    .accessibilityIdentifier("terso.testConnectionButton")

                    Spacer()

                    switch testResult {
                    case .idle:
                        EmptyView()
                    case .testing:
                        ProgressView().controlSize(.small)
                    case .success(let ms):
                        HStack(spacing: 5) {
                            Circle().fill(TersoTheme.engineSystem).frame(width: 7, height: 7)
                            Text("连接成功（\(ms) 毫秒）")
                                .font(.footnote.weight(.medium).monospacedDigit())
                                .foregroundStyle(TersoTheme.engineSystem)
                        }
                    case .failure(let message):
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(TersoTheme.danger)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }

            if let saveError {
                Section {
                    Text(saveError)
                        .font(.footnote)
                        .foregroundStyle(TersoTheme.danger)
                }
            }

            if let editingProfile {
                Section {
                    Button("删除此配置", role: .destructive) {
                        appState.deleteModelProfile(editingProfile)
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle(editingProfile == nil ? "添加模型配置" : "编辑模型配置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存配置") {
                    save()
                }
                .fontWeight(.semibold)
                .disabled(!canSave)
                .accessibilityIdentifier("terso.saveModelButton")
            }
        }
    }

    private func applyPreset(_ newPreset: ModelPreset) {
        preset = newPreset
        testResult = .idle
        if newPreset != .custom {
            baseURL = newPreset.defaultBaseURL
            modelName = newPreset.defaultModelName
            if editingProfile == nil {
                name = newPreset.defaultProfileName
            }
        }
    }

    private func runConnectionTest() {
        let candidate = ModelProfile(
            id: editingProfile?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            preset: preset,
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            modelName: modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        testResult = .testing
        Task {
            let result = await appState.customModelService.testConnection(profile: candidate, apiKey: apiKey)
            testResult = result
        }
    }

    private func save() {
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
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
