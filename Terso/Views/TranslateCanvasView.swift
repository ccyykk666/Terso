import PhotosUI
import SwiftUI
import UIKit

struct TranslateCanvasView: View {
    @Bindable var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var swapRotation: Double = 0
    @State private var showSourcePicker = false
    @State private var showTargetPicker = false
    @State private var showCameraPicker = false
    @State private var showPhotoPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showCopiedCheck = false
    @State private var showCameraPermissionAlert = false

    private var sourceFontSize: CGFloat {
        appState.sourceText.count > 120 ? 20 : 22
    }

    private var targetFontSize: CGFloat {
        appState.translatedText.count > 120 ? 20 : 22
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    languageBar
                    engineSelector

                    #if DEBUG
                    if appState.isUsingDebugFixtureOutput || appState.debugFixtureEnabled {
                        debugFixtureBanner
                    }
                    #endif

                    translationCard

                    if shouldShowToneAndNotes {
                        toneRow
                        if appState.includeUsageNote, let note = appState.usageNote, !note.isEmpty {
                            usageNoteCard(note: note)
                        }
                    }
                }
                .padding(.horizontal, TersoTheme.horizontalPadding)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(TersoTheme.pageBackground.ignoresSafeArea())
            .navigationTitle("Terso")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        appState.shouldOpenAddModelInSettings = false
                        appState.isSettingsPresented = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.body.weight(.medium))
                            .frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("设置")
                    .accessibilityIdentifier("terso.settingsButton")
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = appState.toastMessage {
                    Text(toast)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.black.opacity(0.82)))
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: appState.toastMessage)
            .sheet(isPresented: $showSourcePicker) {
                LanguagePickerSheet(
                    title: "源语言",
                    languages: TranslationLanguage.sourceLanguages,
                    selected: appState.sourceLanguage
                ) { appState.selectSourceLanguage($0) }
            }
            .sheet(isPresented: $showTargetPicker) {
                LanguagePickerSheet(
                    title: "目标语言",
                    languages: TranslationLanguage.concreteLanguages,
                    selected: appState.targetLanguage
                ) { appState.selectTargetLanguage($0) }
            }
            .sheet(isPresented: $showCameraPicker) {
                CameraImagePicker { image in
                    recognizeText(from: image)
                }
            }
            .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotoItem, matching: .images)
            .onChange(of: selectedPhotoItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        recognizeText(from: image)
                    }
                    selectedPhotoItem = nil
                }
            }
            .fullScreenCover(isPresented: $appState.isFullScreenPresented) {
                FullScreenTranslationView(
                    sourceLanguage: appState.effectiveSourceLanguage,
                    targetLanguage: appState.targetLanguage,
                    translatedText: appState.translatedText,
                    pronunciation: appState.pronunciation,
                    speechSynthesizer: appState.speechSynthesizer,
                    onCopy: { appState.copyTranslation() }
                )
            }
            .alert(
                "需要麦克风与语音识别权限",
                isPresented: Binding(
                    get: { appState.speechRecognizer.permissionDenied },
                    set: { appState.speechRecognizer.permissionDenied = $0 }
                )
            ) {
                Button("打开系统设置") { appState.openSystemSettings() }
                Button("改用文字输入", role: .cancel) {
                    appState.isSourceFocused = true
                }
            } message: {
                Text("用于把你说的话实时转为文字并翻译。")
            }
            .alert("需要相机权限", isPresented: $showCameraPermissionAlert) {
                Button("打开系统设置") { appState.openSystemSettings() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("用于拍摄并识别画面中的文字，照片不会上传。")
            }
        }
    }

    // MARK: - 1. Language Capsule Bar

    private var languageBar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(TranslationLanguage.sourceLanguages.prefix(8)) { lang in
                    Button {
                        appState.selectSourceLanguage(lang)
                    } label: {
                        if lang == appState.sourceLanguage {
                            Label(lang.displayName, systemImage: "checkmark")
                        } else {
                            Text(lang.displayName)
                        }
                    }
                }
                Divider()
                Button("更多语言…") { showSourcePicker = true }
            } label: {
                HStack(spacing: 4) {
                    Text(appState.sourceHeaderTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
            }
            .tint(.primary)
            .accessibilityLabel("源语言：\(appState.sourceHeaderTitle)")
            .accessibilityIdentifier("terso.sourceLanguageButton")

            Button {
                if !reduceMotion {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
                        swapRotation += 180
                    }
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                appState.swapLanguages()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .rotationEffect(.degrees(swapRotation))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(TersoTheme.nestedSurface))
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("互换语言")
            .accessibilityValue("当前为\(appState.sourceHeaderTitle)翻译为\(appState.targetLanguage.displayName)")
            .accessibilityIdentifier("terso.swapLanguageButton")

            Menu {
                ForEach(TranslationLanguage.concreteLanguages.prefix(8)) { lang in
                    Button {
                        appState.selectTargetLanguage(lang)
                    } label: {
                        if lang == appState.targetLanguage {
                            Label(lang.displayName, systemImage: "checkmark")
                        } else {
                            Text(lang.displayName)
                        }
                    }
                }
                Divider()
                Button("更多语言…") { showTargetPicker = true }
            } label: {
                HStack(spacing: 4) {
                    Text(appState.targetLanguage.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(TersoTheme.cobalt)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(TersoTheme.cobalt.opacity(0.8))
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
            }
            .accessibilityLabel("目标语言：\(appState.targetLanguage.displayName)")
            .accessibilityIdentifier("terso.targetLanguageButton")
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
        .background(Capsule().fill(TersoTheme.cardSurface))
    }

    // MARK: - 2. Three-Engine Segmented Pill

    private var engineSelector: some View {
        HStack(spacing: 4) {
            ForEach(TranslationEngine.allCases) { engine in
                let isSelected = appState.selectedEngine == engine
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                        appState.selectEngine(engine)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(appState.engineDotColor(for: engine))
                            .frame(width: 6, height: 6)
                        Text(engine.displayName)
                            .font(.footnote.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(TersoTheme.cardSurface)
                                .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(engineAccessibilityLabel(for: engine))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("terso.engine.\(engine.rawValue)")
            }
        }
        .padding(3)
        .frame(height: 38)
        .background(Capsule().fill(Color(.quaternarySystemFill)))
    }

    private func engineAccessibilityLabel(for engine: TranslationEngine) -> String {
        switch engine {
        case .appleIntelligence:
            return "Apple 智能，\(appState.appleIntelligenceAvailability.canvasBadgeText)"
        case .systemTranslation:
            return "系统翻译，离线可用"
        case .customModel:
            let detail = appState.activeModelProfile?.name ?? "未配置"
            return "自定义模型，\(detail)"
        }
    }

    #if DEBUG
    private var debugFixtureBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "wrench.and.screwdriver")
                .font(.caption2)
            Text("模拟器演示 · 非真实模型输出")
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(TersoTheme.warning)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Capsule().fill(TersoTheme.warning.opacity(0.12)))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif

    // MARK: - 3. Unified Translation Card

    private var translationCard: some View {
        VStack(spacing: 0) {
            sourceSection
            Divider()
                .padding(.horizontal, 16)
            targetSection
        }
        .background(
            RoundedRectangle(cornerRadius: TersoTheme.mainCardRadius, style: .continuous)
                .fill(TersoTheme.cardSurface)
        )
    }

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(appState.sourceHeaderTitle)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)

                if let badge = appState.keyboardBadgeText {
                    HStack(spacing: 4) {
                        Image(systemName: "keyboard")
                            .font(.system(size: 10, weight: .semibold))
                        Text(badge)
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(TersoTheme.cobalt)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(TersoTheme.cobaltSoft))
                    .accessibilityLabel(badge)
                    .accessibilityIdentifier("terso.keyboardBadge")
                }

                Spacer()

                if !appState.sourceText.isEmpty {
                    Button {
                        appState.clearSource()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(Color(.tertiaryLabel))
                            .frame(width: 36, height: 36)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空")
                    .accessibilityIdentifier("terso.clearSourceButton")
                }
            }

            LocalizedTextEditor(
                text: Binding(
                    get: { appState.sourceText },
                    set: { appState.handleSourceTextChanged($0) }
                ),
                isFocused: $appState.isSourceFocused,
                locale: appState.effectiveKeyboardLocale,
                autoSwitchKeyboardEnabled: appState.autoSwitchKeyboard,
                placeholder: "输入或粘贴要翻译的文字",
                fontSize: sourceFontSize,
                onActiveKeyboardModeChange: { primary in
                    appState.activeKeyboardPrimaryLanguage = primary
                }
            )
            .frame(minHeight: 76)

            if appState.isOCRRecognizing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在识别文字…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "canvas" {
                HStack(spacing: 8) {
                    Circle().fill(TersoTheme.danger).frame(width: 8, height: 8)
                    Text("正在聆听…")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(TersoTheme.danger)
                    Spacer()
                    Button("停止") {
                        appState.speechRecognizer.stopRecording()
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(TersoTheme.danger)
                }
            }

            sourceBottomBar
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minHeight: 148, alignment: .topLeading)
    }

    @ViewBuilder
    private var sourceBottomBar: some View {
        if appState.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            HStack(spacing: 8) {
                Button {
                    appState.pasteFromClipboard()
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(TersoTheme.cobalt)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(TersoTheme.cobaltSoft))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("terso.pasteButton")

                Button {
                    let loc = appState.effectiveSourceLanguage.locale ?? Locale(identifier: "zh-Hans")
                    appState.speechRecognizer.toggleRecording(locale: loc, tag: "canvas") { transcript in
                        appState.handleSourceTextChanged(transcript)
                    }
                } label: {
                    Label("语音输入", systemImage: "mic")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(TersoTheme.nestedSurface))
                }
                .buttonStyle(.plain)

                Menu {
                    Button {
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            showCameraPicker = true
                        } else {
                            showPhotoPicker = true
                        }
                    } label: {
                        Label("拍照取字", systemImage: "camera")
                    }
                    Button {
                        showPhotoPicker = true
                    } label: {
                        Label("从相册取字", systemImage: "photo.on.rectangle")
                    }
                } label: {
                    Label("拍照取字", systemImage: "camera.viewfinder")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(TersoTheme.nestedSurface))
                }
                .tint(.secondary)
            }
        } else {
            HStack(spacing: 12) {
                Button {
                    appState.speechSynthesizer.toggleSpeak(
                        appState.sourceText,
                        language: appState.effectiveSourceLanguage,
                        identifier: "canvas.source"
                    )
                } label: {
                    Image(systemName: appState.speechSynthesizer.speakingIdentifier == "canvas.source" ? "waveform" : "speaker.wave.2")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(appState.speechSynthesizer.speakingIdentifier == "canvas.source" ? "停止朗读" : "朗读")

                Text("\(appState.sourceText.count) 字")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    let loc = appState.effectiveSourceLanguage.locale ?? Locale(identifier: "zh-Hans")
                    appState.speechRecognizer.toggleRecording(locale: loc, tag: "canvas") { transcript in
                        appState.handleSourceTextChanged(transcript)
                    }
                } label: {
                    Image(systemName: appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "canvas" ? "stop.circle.fill" : "mic")
                        .font(.subheadline)
                        .foregroundStyle(appState.speechRecognizer.isRecording ? TersoTheme.danger : .secondary)
                        .frame(width: 36, height: 36)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("语音输入")

                Menu {
                    Button {
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            showCameraPicker = true
                        } else {
                            showPhotoPicker = true
                        }
                    } label: {
                        Label("拍照取字", systemImage: "camera")
                    }
                    Button {
                        showPhotoPicker = true
                    } label: {
                        Label("从相册取字", systemImage: "photo.on.rectangle")
                    }
                } label: {
                    Image(systemName: "camera.viewfinder")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .contentShape(.rect)
                }
                .accessibilityLabel("拍照取字")
            }
        }
    }

    // MARK: - Target Output Zone

    private var targetSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(appState.targetLanguage.displayName)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(TersoTheme.cobalt)

                Text(appState.engineStatusBadgeText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(TersoTheme.nestedSurface))

                Spacer()

                if appState.isTranslating {
                    Button("停止") {
                        appState.cancelActiveTranslation(silent: true)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(TersoTheme.nestedSurface))
                } else if !appState.translatedText.isEmpty {
                    let isSpeaking = appState.speechSynthesizer.speakingIdentifier == "canvas.target"
                    Button {
                        appState.speechSynthesizer.toggleSpeak(
                            appState.translatedText,
                            language: appState.targetLanguage,
                            identifier: "canvas.target"
                        )
                    } label: {
                        Image(systemName: isSpeaking ? "waveform" : "speaker.wave.2.fill")
                            .font(.subheadline)
                            .foregroundStyle(TersoTheme.cobalt)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(TersoTheme.cobaltSoft))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isSpeaking ? "停止朗读" : "朗读")
                }
            }

            targetContentBody

            if !appState.translatedText.isEmpty && !appState.isTranslating {
                targetActionToolbar
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minHeight: 152, alignment: .topLeading)
    }

    @ViewBuilder
    private var targetContentBody: some View {
        if let failure = appState.currentFailure {
            failureGuidanceCard(failure)
        } else if appState.selectedEngine == .customModel && appState.activeModelProfile == nil {
            unconfiguredCustomModelCard
        } else if appState.selectedEngine == .appleIntelligence && !appState.appleIntelligenceAvailability.isAvailable && !debugFixtureActive {
            appleIntelligenceUnavailableCard(appState.appleIntelligenceAvailability)
        } else if appState.isTranslating && appState.translatedText.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在翻译…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 12)
        } else if !appState.translatedText.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .bottom, spacing: 2) {
                    Text(appState.translatedText)
                        .font(.system(size: targetFontSize, weight: .semibold))
                        .foregroundStyle(TersoTheme.cobalt)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if appState.isTranslating {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(TersoTheme.cobalt)
                        .frame(width: 2, height: 18)
                        .opacity(0.8)
                }
                if let pron = appState.pronunciation, !pron.isEmpty {
                    Text(pron)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        } else {
            Spacer(minLength: 24)
        }
    }

    private var debugFixtureActive: Bool {
        #if DEBUG
        return appState.debugFixtureEnabled
        #else
        return false
        #endif
    }

    private var unconfiguredCustomModelCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "key.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(TersoTheme.warning)
                Text("尚未配置自定义模型")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(TersoTheme.warning)
            }
            Text("填入你的接口地址与访问密钥即可使用，所有配置仅保存在本机。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button {
                    appState.openModelConfigurationFromCanvas()
                } label: {
                    Text("前往配置")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(TersoTheme.cobalt))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("terso.goConfigureModelButton")

                Button {
                    appState.selectEngine(.systemTranslation)
                } label: {
                    Text("改用系统翻译")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color(.systemGray5)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: TersoTheme.nestedCardRadius, style: .continuous)
                .fill(TersoTheme.nestedSurface)
        )
    }

    private func appleIntelligenceUnavailableCard(_ status: AppleIntelligenceAvailability) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(TersoTheme.warning)
                Text(status.unavailableTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            Text(status.unavailableMessage)
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                if status == .notEnabled {
                    Button {
                        appState.openSystemSettings()
                    } label: {
                        Text("打开系统设置")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(TersoTheme.cobalt))
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    appState.selectEngine(.systemTranslation)
                } label: {
                    Text("改用系统翻译")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(status == .notEnabled ? Color.primary : Color.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(status == .notEnabled ? Color(.systemGray5) : TersoTheme.cobalt))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: TersoTheme.nestedCardRadius, style: .continuous)
                .fill(TersoTheme.nestedSurface)
        )
    }

    @ViewBuilder
    private func failureGuidanceCard(_ failure: TranslationFailure) -> some View {
        if case .unconfiguredCustomModel = failure {
            unconfiguredCustomModelCard
        } else if case .appleIntelligenceUnavailable(let status) = failure {
            appleIntelligenceUnavailableCard(status)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(TersoTheme.danger)
                    Text(failure.errorDescription ?? "翻译未能完成")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                }
                HStack(spacing: 8) {
                    Button {
                        appState.triggerTranslation(immediate: true)
                    } label: {
                        Text("重试")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(TersoTheme.cobalt))
                    }
                    .buttonStyle(.plain)

                    if appState.selectedEngine == .customModel {
                        Button {
                            appState.shouldOpenAddModelInSettings = false
                            appState.isSettingsPresented = true
                        } label: {
                            Text("检查配置")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(Color(.systemGray5)))
                        }
                        .buttonStyle(.plain)
                    }

                    if appState.selectedEngine != .systemTranslation {
                        Button {
                            appState.selectEngine(.systemTranslation)
                        } label: {
                            Text("改用系统翻译")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(Color(.systemGray5)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: TersoTheme.nestedCardRadius, style: .continuous)
                    .fill(TersoTheme.nestedSurface)
            )
        }
    }

    private var targetActionToolbar: some View {
        HStack(spacing: 14) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                appState.copyTranslation()
                showCopiedCheck = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    showCopiedCheck = false
                }
            } label: {
                Image(systemName: showCopiedCheck ? "checkmark" : "doc.on.doc")
                    .font(.subheadline)
                    .foregroundStyle(showCopiedCheck ? TersoTheme.engineSystem : .secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("复制")

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                appState.toggleFavoriteCurrent()
            } label: {
                Image(systemName: appState.isCurrentFavorite ? "star.fill" : "star")
                    .font(.subheadline)
                    .foregroundStyle(appState.isCurrentFavorite ? TersoTheme.favoriteGold : .secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(appState.isCurrentFavorite ? "已收藏" : "收藏")
            .accessibilityIdentifier("terso.favoriteButton")

            Button {
                appState.isFullScreenPresented = true
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("全屏展示")
            .accessibilityIdentifier("terso.fullScreenButton")

            Spacer()

            Button {
                appState.triggerTranslation(immediate: true)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("重译")
        }
        .padding(.top, 4)
    }

    // MARK: - 4. Tone Chips & Collapsible Usage Note

    private var shouldShowToneAndNotes: Bool {
        guard !appState.translatedText.isEmpty else { return false }
        if appState.selectedEngine == .customModel { return true }
        #if DEBUG
        if appState.isUsingDebugFixtureOutput { return true }
        #endif
        return false
    }

    private var toneRow: some View {
        HStack(spacing: 8) {
            ForEach(TranslationTone.allCases) { tone in
                let active = appState.selectedTone == tone
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    appState.selectTone(tone)
                } label: {
                    Text(tone.displayName)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(active ? .white : .secondary)
                        .padding(.horizontal, 16)
                        .frame(height: 32)
                        .background(Capsule().fill(active ? TersoTheme.cobalt : TersoTheme.cardSurface))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
            Spacer()
        }
    }

    private func usageNoteCard(note: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                    appState.isUsageNoteExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(TersoTheme.cobalt)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(TersoTheme.cobaltSoft))
                    Text("表达说明")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(appState.isUsageNoteExpanded ? "收起" : "查看表达说明")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(TersoTheme.cobalt)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if appState.isUsageNoteExpanded {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 32)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: TersoTheme.nestedCardRadius, style: .continuous)
                .fill(TersoTheme.cardSurface)
        )
    }

    // MARK: - OCR Helper

    private func recognizeText(from image: UIImage) {
        appState.isOCRRecognizing = true
        Task {
            let recognized = await VisionOCRService.recognizeText(from: image)
            appState.isOCRRecognizing = false
            if let recognized, !recognized.isEmpty {
                appState.handleSourceTextChanged(recognized)
                appState.triggerTranslation(immediate: true)
            } else {
                appState.showToast("没有识别到可翻译的文字，换一张更清晰的照片试试。")
            }
        }
    }
}

// MARK: - Full Screen Translation View

struct FullScreenTranslationView: View {
    let sourceLanguage: TranslationLanguage
    let targetLanguage: TranslationLanguage
    let translatedText: String
    let pronunciation: String?
    let speechSynthesizer: SpeechSynthesizerManager
    let onCopy: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()

            VStack(spacing: 24) {
                HStack {
                    Text("\(sourceLanguage.shortName) → \(targetLanguage.shortName)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(TersoTheme.nestedSurface))

                    Spacer()

                    Button {
                        speechSynthesizer.stop()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(TersoTheme.nestedSurface))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier("terso.closeFullScreenButton")
                }

                Spacer()

                VStack(spacing: 14) {
                    Text(translatedText)
                        .font(.system(size: 40, weight: .bold))
                        .foregroundStyle(TersoTheme.cobalt)
                        .minimumScaleFactor(0.45)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)

                    if let pronunciation, !pronunciation.isEmpty {
                        Text(pronunciation)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 12)

                Spacer()

                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        let isSpeaking = speechSynthesizer.speakingIdentifier == "fullscreen"
                        Button {
                            speechSynthesizer.toggleSpeak(translatedText, language: targetLanguage, identifier: "fullscreen")
                        } label: {
                            Label(isSpeaking ? "停止朗读" : "朗读", systemImage: isSpeaking ? "waveform" : "speaker.wave.2.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 12)
                                .background(Capsule().fill(TersoTheme.cobalt))
                        }
                        .buttonStyle(.plain)

                        Button {
                            onCopy()
                            copied = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copied = false
                            }
                        } label: {
                            Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 12)
                                .background(Capsule().fill(TersoTheme.nestedSurface))
                        }
                        .buttonStyle(.plain)
                    }

                    Text("递给对方即可阅读")
                        .font(.caption)
                        .foregroundStyle(Color(.tertiaryLabel))
                }
            }
            .padding(20)
        }
    }
}
