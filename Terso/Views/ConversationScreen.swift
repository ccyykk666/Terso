import SwiftUI

struct ConversationScreen: View {
    @Bindable var state: AppState
    @State private var facing = false
    @State private var clear = false
    @State private var top = ""
    @State private var bottom = ""
    @State private var focus: ConversationTurn.SpeakerSide?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    typealias Side = ConversationTurn.SpeakerSide

    var body: some View {
        VStack(spacing: 0) {
            if let banner = state.conversationFallbackBanner {
                Text(banner).font(.footnote).foregroundStyle(.secondary).padding(8)
            }
            if facing {
                if focus != .bottom {
                    half(.top).rotationEffect(.degrees(state.isTopFlipped && focus == nil ? 180 : 0))
                }
                if focus == nil { swapControl }
                if focus != .top { half(.bottom) }
            } else {
                transcript
                VStack(spacing: 6) {
                    if focus != .bottom {
                        composer(.top).padding(.trailing, 48)
                    }
                    if focus != .top {
                        composer(.bottom).padding(.leading, 48)
                    }
                }.padding(.horizontal, 16).padding(.vertical, 10)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(facing ? "面对面" : "对话")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(facing ? .hidden : .visible, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(facing ? "并排对话" : "面对面", systemImage: facing ? "bubble.left.and.bubble.right" : "person.2") {
                    focus = nil
                    facing.toggle()
                }.labelStyle(.titleAndIcon)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if focus != nil {
                    Button("完成", systemImage: "keyboard.chevron.compact.down") { focus = nil }
                }
                Menu("更多", systemImage: "ellipsis") {
                    Toggle("自动朗读", isOn: $state.autoSpeakConversation)
                    if facing { Toggle("翻转上半屏", isOn: $state.isTopFlipped) }
                    SettingsButton(state: state)
                    Button("清空对话", systemImage: "trash", role: .destructive) { clear = true }
                        .disabled(state.conversationTurns.isEmpty)
                }
            }
        }
        .confirmationDialog("清空本次对话？", isPresented: $clear, titleVisibility: .visible) {
            Button("清空对话", role: .destructive) { state.clearConversation() }
        }
    }

    private var swapControl: some View {
        Divider().overlay {
            Button("翻转上半屏", systemImage: state.isTopFlipped ? "arrow.up.arrow.down" : "arrow.down.arrow.up") {
                state.isTopFlipped.toggle()
            }
            .buttonStyle(.glass).buttonBorderShape(.circle).labelStyle(.iconOnly)
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(state.conversationTurns) { turn in
                        HStack(spacing: 6) {
                            if turn.side == .bottom { playback(turn) }
                            VStack(alignment: .leading, spacing: 6) {
                                Text(turn.sourceText).font(.title3.weight(.semibold))
                                if turn.isStreaming && turn.translatedText.isEmpty { ProgressView() }
                                else {
                                    Text(turn.translatedText).font(.title3.weight(.semibold))
                                        .foregroundStyle(TersoTheme.accent)
                                }
                            }
                            .textSelection(.enabled).padding(16)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: bubble(turn.side))
                            if turn.side == .top { playback(turn) }
                        }
                        .frame(maxWidth: .infinity, alignment: turn.side == .top ? .leading : .trailing)
                        .id(turn.id)
                    }
                }.padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onChange(of: state.conversationTurns.last?.id) {
                if let id = state.conversationTurns.last?.id {
                    withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
        }
    }

    private func playback(_ turn: ConversationTurn) -> some View {
        SpeechButton(state: state, text: turn.translatedText,
                     language: .language(forCode: turn.targetLanguageCode), id: turn.id.uuidString)
            .disabled(turn.translatedText.isEmpty)
    }

    private func bubble(_ side: Side) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: side == .top ? 5 : 22,
                               bottomTrailingRadius: side == .bottom ? 5 : 22, topTrailingRadius: 22)
    }

    private func half(_ side: Side) -> some View {
        VStack {
            ScrollView {
                if let turn = state.conversationTurns.last {
                    let original = turn.side == side
                    Text(original ? turn.sourceText : turn.translatedText).font(.title2).textSelection(.enabled)
                    if turn.isStreaming && !original { ProgressView() }
                    else { play(turn, original: original) }
                } else { Text("等待对话").foregroundStyle(.secondary) }
            }.defaultScrollAnchor(.center, for: .alignment)
            composer(side)
        }.padding().frame(maxHeight: .infinity)
    }

    private func play(_ turn: ConversationTurn, original: Bool) -> some View {
        let id = "\(turn.id)-\(original)"
        let playing = state.speechSynthesizer.speakingIdentifier == id
        return Button(playing ? "停止" : "朗读", systemImage: playing ? "stop.fill" : "speaker.wave.2") {
            state.speechSynthesizer.toggleSpeak(original ? turn.sourceText : turn.translatedText,
                language: .language(forCode: original ? turn.sourceLanguageCode : turn.targetLanguageCode), identifier: id)
        }.font(.subheadline)
    }

    private func composer(_ side: Side) -> some View {
        let language = side == .top ? state.topLanguage : state.bottomLanguage
        let draft = side == .top ? $top : $bottom
        let tag = side == .top ? "conv.top" : "conv.bottom"
        let recording = state.speechRecognizer.activeTag == tag && state.speechRecognizer.isRecording
        let send = !draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !recording
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Menu {
                    ForEach(TranslationLanguage.concreteLanguages) { choice in
                        Button {
                            if side == .top {
                                if choice == state.bottomLanguage { state.bottomLanguage = language }
                                state.topLanguage = choice
                            } else {
                                if choice == state.topLanguage { state.topLanguage = language }
                                state.bottomLanguage = choice
                            }
                        } label: {
                            if choice == language { Label(choice.displayName, systemImage: "checkmark") }
                            else { Text(choice.displayName) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(language.displayName).font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                    }.foregroundStyle(.primary).frame(minHeight: 28)
                }
                .disabled(state.speechRecognizer.isRecording)
                ConversationEditor(text: draft, focus: $focus, side: side, language: language,
                                   automatic: state.autoSwitchKeyboard) {
                    state.submitConversationText(draft.wrappedValue, from: side)
                    draft.wrappedValue = ""
                }
                .allowsHitTesting(!recording)
            }
            Button {
                if send {
                    state.submitConversationText(draft.wrappedValue, from: side)
                    draft.wrappedValue = ""
                } else {
                    focus = nil
                    state.speechRecognizer.toggleRecording(locale: language.locale ?? .current, tag: tag,
                        onPartialResult: { draft.wrappedValue = $0 },
                        onFinalResult: { text in
                            draft.wrappedValue = ""
                            state.submitConversationText(text, from: side)
                        })
                }
            } label: {
                Image(systemName: send ? "arrow.up" : (recording ? "stop.fill" : "mic.fill"))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.glassProminent).buttonBorderShape(.circle).controlSize(.regular)
            .tint(recording ? .red : TersoTheme.accent)
            .disabled(state.speechRecognizer.isRecording && !recording)
            .accessibilityLabel(send ? "发送" : (recording ? "停止录音" : "语音输入"))
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: bubble(side))
    }
}
