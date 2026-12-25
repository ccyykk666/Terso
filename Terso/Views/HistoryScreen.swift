import SwiftUI

struct HistoryScreen: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var records: [TranslationRecord] = []
    @State private var favorites = true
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
                    .listRowSeparator(.hidden)
                    .listRowBackground(RoundedRectangle(cornerRadius: 22).fill(Color(uiColor: .secondarySystemGroupedBackground)).padding(.vertical, 4))
                    .swipeActions {
                        Button("删除", systemImage: "trash", role: .destructive) { state.deleteRecord(record) }
                    }
                    .contextMenu {
                        Button("复制译文", systemImage: "doc.on.doc") { UIPasteboard.general.string = record.translatedText }
                        ShareLink(item: record.translatedText)
                    }
            }
        }
        .navigationTitle(favorites ? "个人收藏" : "历史记录")
        .searchable(text: $query, prompt: "搜索原文、译文或语言")
        .toolbar {
            Button("清除未收藏记录", systemImage: "trash") { confirm = true }
                .disabled(!records.contains { !$0.isFavorite })
            Button("关闭", systemImage: "xmark") { dismiss() }
        }
        .confirmationDialog("收藏将保留，其他记录将永久删除。", isPresented: $confirm, titleVisibility: .visible) {
            Button("清除未收藏记录", role: .destructive) { state.clearUnfavoritedHistory() }
        }
        .onChange(of: state.phrasebookVersion, initial: true) { records = state.fetchAllRecords() }
    }

    private func row(_ record: TranslationRecord) -> some View {
        let id = "history.\(record.id)"
        return VStack(alignment: .leading, spacing: 12) {
            SavedPhrase(state: state, language: record.sourceLanguage, text: record.sourceText,
                        id: id + ".original", translated: false)
            Divider()
            SavedPhrase(state: state, language: record.targetLanguage, text: record.translatedText,
                        id: id + ".translated", translated: true)
            HStack(spacing: 4) {
                Button(record.isFavorite ? "取消收藏" : "收藏", systemImage: record.isFavorite ? "star.fill" : "star") {
                    state.toggleFavorite(record: record)
                }
                Button("复制", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = record.translatedText
                    AccessibilityNotification.Announcement("已复制").post()
                }
                Spacer()
                Button("在翻译页打开", systemImage: "arrow.up.forward") {
                    state.loadRecordIntoCanvas(record)
                    dismiss()
                }
            }
            .labelStyle(.iconOnly).buttonStyle(TranslationActionStyle())
            .font(.title3).foregroundStyle(TersoTheme.accent).padding(.horizontal, -8)
        }.padding(.top, 8)
    }
}
