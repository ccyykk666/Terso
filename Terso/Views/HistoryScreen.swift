import SwiftUI

struct HistoryScreen: View {
    let state: AppState
    @State private var records: [TranslationRecord] = []
    @State private var favorites = false
    @State private var query = ""
    @State private var confirm = false

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let results = records.filter { record in
            (!favorites || record.isFavorite) && (term.isEmpty ||
                [record.sourceText, record.translatedText, record.normalizedPairLabel].contains {
                    $0.localizedStandardContains(term)
                })
        }
        List {
            Picker("筛选", selection: $favorites) {
                Text("全部").tag(false)
                Text("收藏").tag(true)
            }
            .pickerStyle(.segmented)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            if results.isEmpty {
                Group {
                    if state.modelContext == nil {
                        ContentUnavailableView("无法打开历史记录", systemImage: "exclamationmark.triangle")
                    } else if !term.isEmpty {
                        ContentUnavailableView.search(text: term)
                    } else {
                        ContentUnavailableView(favorites ? "还没有收藏" : "暂无翻译记录",
                            systemImage: favorites ? "star" : "clock",
                            description: Text(favorites ? "点按译文旁的星标，即可在这里查看。" : "完成翻译后，记录将显示在这里。"))
                    }
                }.listRowBackground(Color.clear)
            }
            ForEach(results) { record in
                row(record)
                    .swipeActions {
                        Button("删除", systemImage: "trash", role: .destructive) { state.deleteRecord(record) }
                    }
                    .contextMenu {
                        Button("复制译文", systemImage: "doc.on.doc") { UIPasteboard.general.string = record.translatedText }
                        ShareLink(item: record.translatedText)
                    }
            }
        }
        .navigationTitle("历史")
        .searchable(text: $query, prompt: "搜索原文、译文或语言")
        .toolbar {
            Button("清除未收藏记录", systemImage: "trash") { confirm = true }
                .disabled(!records.contains { !$0.isFavorite })
            SettingsButton(state: state)
        }
        .confirmationDialog("收藏将保留，其他记录将永久删除。", isPresented: $confirm, titleVisibility: .visible) {
            Button("清除未收藏记录", role: .destructive) { state.clearUnfavoritedHistory() }
        }
        .onChange(of: state.phrasebookVersion, initial: true) { records = state.fetchAllRecords() }
    }

    private func row(_ record: TranslationRecord) -> some View {
        let id = "history.\(record.id)"
        let playing = state.speechSynthesizer.speakingIdentifier == id
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(record.normalizedPairLabel)
                Spacer()
                Text(record.createdAt, style: .relative)
            }.font(.caption).foregroundStyle(.secondary)
            Button { state.loadRecordIntoCanvas(record) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(record.sourceText).foregroundStyle(.secondary)
                    Text(record.translatedText).font(.headline)
                }
                .multilineTextAlignment(.leading).lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("在翻译页打开")
            HStack {
                Button(playing ? "停止" : "朗读", systemImage: playing ? "stop.fill" : "speaker.wave.2") {
                    state.speechSynthesizer.toggleSpeak(record.translatedText, language: record.targetLanguage, identifier: id)
                }
                Spacer()
                Button(record.isFavorite ? "取消收藏" : "收藏", systemImage: record.isFavorite ? "star.fill" : "star") {
                    state.toggleFavorite(record: record)
                }.tint(record.isFavorite ? TersoTheme.favoriteGold : TersoTheme.accent)
            }.buttonStyle(.borderless).font(.subheadline).frame(minHeight: 44)
        }.padding(.top, 6)
    }
}
