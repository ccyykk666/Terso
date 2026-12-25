import SwiftUI

struct ModelSettings: View {
    @Bindable var state: AppState
    @State private var editor: ModelProfile?
    @State private var adding = false
    @State private var errorText = ""
    @State private var logout: AIProviderChannel?

    var body: some View {
        Form {
            Section("账户") {
                account(.chatGPT, state.chatGPTState)
                if state.chatGPTMissingPlanScope {
                    Button("重新授权 ChatGPT") { login(.chatGPT, consent: true) }
                }
                account(.openRouter, state.openRouterState)
            }
            Section("手动配置") {
                ForEach(state.modelProfiles) { profile in
                    HStack {
                        Button {
                            state.selectModelProfile(profile)
                            state.preferredAIChannel = .manualProfile
                        } label: {
                            VStack(alignment: .leading) {
                                Text(profile.name)
                                Text(profile.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if state.activeModelProfileID == profile.id && state.effectivePrimaryAIChannel == .manualProfile {
                            Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("已选")
                        }
                        Button("编辑", systemImage: "pencil") { editor = profile }.labelStyle(.iconOnly)
                    }.buttonStyle(.borderless)
                    .swipeActions { Button("删除", role: .destructive) { state.deleteModelProfile(profile) } }
                }
                Button("添加模型", systemImage: "plus") { adding = true }
            }
            if let channel = state.effectivePrimaryAIChannel {
                Section("首选服务") {
                    Picker("服务", selection: Binding(get: { channel }, set: { state.preferredAIChannel = $0 })) {
                        ForEach(state.availableAIChannels) { Text($0.displayName).tag($0) }
                    }
                    parameters(channel)
                    if !state.activeSupportedReasoningLevels.isEmpty {
                        Picker("思考强度", selection: $state.reasoningEffort) {
                            ForEach(state.activeSupportedReasoningLevels) { Text($0.displayName).tag($0) }
                        }
                    }
                }
                Section {
                    Button("测试连接") {
                        switch channel {
                        case .chatGPT: state.testChatGPTConnection()
                        case .openRouter: state.testOpenRouterConnection()
                        case .manualProfile: state.testManualProfileConnection()
                        }
                    }
                    ConnectionStatus(result: channel == .chatGPT ? state.chatGPTConnectionTest :
                        (channel == .openRouter ? state.openRouterConnectionTest : state.manualConnectionTest))
                    if let message = state.lastAIErrorSummary { Text(message).font(.footnote) }
                }
            }
        }
        .navigationTitle("账户与模型")
        .sheet(isPresented: $adding) { ProfileEditor(state: state) }
        .sheet(item: $editor) { ProfileEditor(state: state, profile: $0) }
        .alert("登录失败", isPresented: Binding(get: { !errorText.isEmpty }, set: { if !$0 { errorText = "" } })) {
            Button("好", role: .cancel) {}
        } message: { Text(errorText) }
        .confirmationDialog("退出 \(logout?.displayName ?? "")？", isPresented: Binding(
            get: { logout != nil }, set: { if !$0 { logout = nil } }), presenting: logout) { channel in
            Button("退出登录", role: .destructive) {
                if channel == .chatGPT { state.signOutChatGPT() } else { state.signOutOpenRouter() }
            }
        }
    }

    private func login(_ channel: AIProviderChannel, consent: Bool = false) {
        Task {
            do {
                if channel == .chatGPT { try await state.signInWithChatGPT(anchor: nil, forceConsent: consent) }
                else { try await state.signInWithOpenRouter(anchor: nil) }
            } catch OAuthError.userCancelled { return }
            catch { errorText = error.localizedDescription }
        }
    }

    private func account(_ channel: AIProviderChannel, _ status: OAuthAccountState) -> some View {
        Button {
            if status.isConnected { logout = channel } else { login(channel) }
        } label: {
            LabeledContent(channel.displayName) {
                switch status {
                case .disconnected: Text("登录")
                case .expired: Text("重新登录")
                case .authenticating: ProgressView()
                case .connected(let subtitle): Text(subtitle ?? "已登录")
                }
            }
        }.disabled(status == .authenticating)
    }

    @ViewBuilder private func parameters(_ channel: AIProviderChannel) -> some View {
        switch channel {
        case .chatGPT:
            let choices = state.chatGPTAvailableModels
            Picker("模型", selection: $state.chatGPTModelSlug) {
                Text("自动").tag(nil as String?)
                if let current = state.chatGPTModelSlug, !choices.contains(where: { $0.slug == current }) {
                    Text(current).tag(Optional(current))
                }
                ForEach(choices) { Text($0.displayName).tag(Optional($0.slug)) }
            }
            Button("刷新模型") { Task { await state.refreshChatGPTModels() } }.disabled(state.isRefreshingChatGPTModels)
        case .openRouter:
            routerPicker("文字模型", selection: $state.openRouterTextModel, vision: false)
            routerPicker("视觉模型", selection: $state.openRouterVisionModel, vision: true)
            Button("刷新模型") { Task { await state.refreshOpenRouterModels() } }.disabled(state.isRefreshingOpenRouterModels)
        case .manualProfile:
            if let profile = state.activeModelProfile {
                LabeledContent("文字模型", value: profile.modelName)
                LabeledContent("视觉模型", value: profile.effectiveVisionModelName)
            }
        }
    }

    private func routerPicker(_ title: String, selection: Binding<String>, vision: Bool) -> some View {
        let presets = vision ? OpenRouterModelOption.visionPresets : OpenRouterModelOption.textPresets
        let catalog = state.openRouterCatalog.filter { !vision || $0.supportsVision }
        let options = catalog.isEmpty ? presets : catalog.map {
            OpenRouterModelOption(id: $0.id, displayName: $0.displayName, supportsVision: $0.supportsVision)
        }
        return Picker(title, selection: selection) {
            if !options.contains(where: { $0.id == selection.wrappedValue }) {
                Text(selection.wrappedValue).tag(selection.wrappedValue)
            }
            ForEach(options) { Text($0.displayName).tag($0.id) }
        }.pickerStyle(.navigationLink)
    }
}

private struct ConnectionStatus: View {
    let result: ConnectionTestResult
    var body: some View {
        switch result {
        case .idle: EmptyView()
        case .testing: ProgressView("正在测试…")
        case .success(let ms): Label("已连接 · \(ms) 毫秒", systemImage: "checkmark.circle")
        case .failure(let message): Label(message, systemImage: "exclamationmark.triangle")
        }
    }
}

struct ProfileEditor: View {
    let state: AppState
    let editing: Bool
    @State private var profile: ModelProfile
    @State private var key: String
    @State private var models: [RemoteModelDescriptor] = []
    @State private var result = ConnectionTestResult.idle
    @State private var loading = false
    @Environment(\.dismiss) private var dismiss

    init(state: AppState, profile: ModelProfile? = nil) {
        self.state = state
        editing = profile != nil
        let preset = ModelPreset.openAI
        _profile = State(initialValue: profile ?? ModelProfile(name: preset.defaultProfileName, preset: preset,
            baseURL: preset.defaultBaseURL, modelName: preset.defaultModelName, visionModelName: preset.defaultVisionModelName))
        _key = State(initialValue: profile.flatMap { state.keychain.loadKey(for: $0.id) } ?? "")
    }

    private var valid: Bool {
        guard let url = URL(string: profile.baseURL), let scheme = url.scheme,
              ["https", "http"].contains(scheme), url.host != nil else { return false }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("服务") {
                    Picker("提供商", selection: $profile.preset) {
                        ForEach(ModelPreset.allCases) { Text($0.displayName).tag($0) }
                    }.onChange(of: profile.preset) {
                        let preset = profile.preset
                        profile.name = preset.defaultProfileName
                        profile.baseURL = preset.defaultBaseURL
                        profile.modelName = preset.defaultModelName
                        profile.visionModelName = preset.defaultVisionModelName
                        key = ""
                    }
                    TextField("名称", text: $profile.name)
                    TextField("API 地址", text: $profile.baseURL).keyboardType(.URL)
                        .onChange(of: profile.baseURL) { models = []; result = .idle }
                    SecureField("API 密钥", text: $key)
                }
                Section("模型") {
                    TextField("文字模型", text: $profile.modelName)
                    TextField("视觉模型（可选）", text: Binding(
                        get: { profile.visionModelName ?? "" }, set: { profile.visionModelName = $0 }))
                    Button("获取模型列表") { fetch() }.disabled(!valid || loading)
                    if loading { ProgressView() }
                    if !models.isEmpty {
                        Menu("选择文字模型") {
                            ForEach(models) { model in Button(model.displayName) { profile.modelName = model.id } }
                        }
                        Menu("选择视觉模型") {
                            ForEach(models) { model in Button(model.displayName) { profile.visionModelName = model.id } }
                        }
                    }
                }
                Section {
                    Button("测试连接") {
                        result = .testing
                        Task { result = await state.customModelService.testConnection(profile: profile, apiKey: key) }
                    }.disabled(!valid || profile.modelName.isEmpty || result == .testing)
                    ConnectionStatus(result: result)
                }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle(editing ? "编辑模型" : "添加模型")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do { try state.saveModelProfile(profile, apiKey: key); dismiss() }
                        catch { result = .failure(error.localizedDescription) }
                    }.disabled(!valid || profile.modelName.isEmpty || profile.name.isEmpty)
                }
            }
        }
    }

    private func fetch() {
        loading = true
        Task {
            defer { loading = false }
            do {
                models = try await state.modelCatalogService.fetchOpenAICompatibleModels(baseURL: profile.baseURL, apiKey: key)
                result = models.isEmpty ? .failure("未返回可用模型") : .idle
            } catch { result = .failure(error.localizedDescription) }
        }
    }
}
