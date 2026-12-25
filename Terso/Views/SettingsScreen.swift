import SwiftUI

struct SettingsScreen: View {
    @Bindable var state: AppState
    @State private var feedback = false
    @State private var clear = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("翻译") {
                    Toggle(isOn: $state.autoSwitchKeyboard) { Label("自动切换键盘", systemImage: "keyboard") }
                    Toggle(isOn: $state.includeUsageNote) { Label("表达说明", systemImage: "text.book.closed") }
                    NavigationLink {
                        EngineOrder(state: state)
                    } label: {
                        VStack(alignment: .leading) {
                            Label("引擎顺序", systemImage: "arrow.up.arrow.down")
                            Text(state.engineOrderSummary).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button("离线语言包", systemImage: "arrow.down.circle") { state.openSystemSettings() }
                }
                Section("智能服务") {
                    NavigationLink {
                        ModelSettings(state: state)
                    } label: {
                        LabeledContent("账户与模型", value: state.activeModelDisplayName)
                    }
                    NavigationLink("提示词") { PromptSettings(state: state) }
                    Picker("AI 超时", selection: $state.aiTimeoutSeconds) {
                        ForEach(AITimeoutOption.allCases) { Text($0.displayName).tag($0.rawValue) }
                    }
                    LabeledContent("Apple 智能", value: state.appleIntelligenceAvailability.settingsStatusText)
                }
                Section("相机与汇率") {
                    Picker("默认币种", selection: $state.preferredTargetCurrencyCode) {
                        Text("自动").tag(nil as String?)
                        ForEach(CurrencyInfo.supported, id: \.code) { Text($0.menuTitle).tag(Optional($0.code)) }
                    }
                    Button { state.refreshExchangeRatesIfNeeded(force: true) } label: {
                        HStack {
                            Text("更新汇率")
                            Spacer()
                            if state.isRefreshingRates { ProgressView() }
                            else { Text(state.exchangeRates?.shortUpdateTime ?? "未更新").foregroundStyle(.secondary) }
                        }
                    }.disabled(state.isRefreshingRates)
                }
                Section {
                    Button("清除未收藏记录", role: .destructive) { clear = true }
                    Button("意见反馈", systemImage: "envelope") { feedback = true }
                    LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                    #if DEBUG
                    Toggle("使用测试数据", isOn: $state.debugFixtureEnabled)
                    #endif
                }
                Section { MadeWithAirBuild() }.listRowBackground(Color.clear)
            }
            .navigationTitle("设置")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .sheet(isPresented: $feedback) { FeedbackView() }
            .sheet(isPresented: $state.shouldOpenAddModelInSettings) { ProfileEditor(state: state) }
            .confirmationDialog("永久删除未收藏的记录？", isPresented: $clear, titleVisibility: .visible) {
                Button("清除记录", role: .destructive) { state.clearUnfavoritedHistory() }
            }
        }
    }
}

private struct EngineOrder: View {
    @Bindable var state: AppState
    var body: some View {
        List {
            Section {
                ForEach(state.engineOrder) { engine in
                    Label(engine.orderListName, systemImage: engine.systemIconName)
                }.onMove { indices, offset in state.engineOrder.move(fromOffsets: indices, toOffset: offset) }
            } footer: { Text("拖动调整优先顺序。当前引擎不可用时，会依次尝试其他引擎。") }
            Button("恢复默认顺序") { state.resetEngineOrder() }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("引擎顺序")
    }
}

private struct PromptSettings: View {
    let state: AppState
    var body: some View {
        List {
            ForEach(PromptTarget.allCases) { target in
                NavigationLink {
                    PromptEditor(state: state, target: target)
                } label: {
                    LabeledContent(target.displayName, value: state.isPromptCustomized(for: target) ? "自定义" : "默认")
                }
            }
            if !state.savedPromptPresets.isEmpty {
                Section("已存预设") {
                    ForEach(state.savedPromptPresets) { preset in
                        NavigationLink {
                            PromptEditor(state: state, target: preset.target, initial: preset.body)
                        } label: {
                            LabeledContent(preset.name, value: preset.target.shortName)
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) { state.deletePromptPreset(preset) }
                        }
                    }
                }
            }
        }.navigationTitle("提示词")
    }
}

private struct PromptEditor: View {
    let state: AppState
    let target: PromptTarget
    @State private var draft: String
    @State private var naming = false
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    init(state: AppState, target: PromptTarget, initial: String? = nil) {
        self.state = state
        self.target = target
        _draft = State(initialValue: initial ?? state.promptTemplate(for: target))
    }

    var body: some View {
        Form {
            Section {
                TextEditor(text: $draft).frame(minHeight: 240).accessibilityLabel("提示词")
            } footer: { Text(target.availablePlaceholders.joined(separator: "  ")) }
            Button("存为预设") { naming = true }
            Button("恢复默认内容") { draft = target.defaultTemplate }
        }
        .navigationTitle(target.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("保存") { state.savePrompt(draft, for: target); dismiss() } }
        .alert("存为预设", isPresented: $naming) {
            TextField("预设名称", text: $name)
            Button("保存") { state.savePromptPreset(name: name, target: target, body: draft) }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) {}
        }
    }
}
