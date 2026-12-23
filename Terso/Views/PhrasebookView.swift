import SwiftData
import SwiftUI

struct PhrasebookView: View {
    @Bindable var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \TranslationRecord.createdAt, order: .reverse) private var records: [TranslationRecord]

    enum Segment: String, CaseIterable {
        case history = "历史"
        case favorites = "收藏"
    }

    @State private var selectedSegment: Segment = .history
    @State private var searchQuery = ""
    @State private var selectedPairFilter: String?

    private var baseRecords: [TranslationRecord] {
        switch selectedSegment {
        case .history: records
        case .favorites: records.filter(\.isFavorite)
        }
    }

    private var availablePairs: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in baseRecords {
            let pair = item.normalizedPairLabel
            if seen.insert(pair).inserted {
                result.append(pair)
            }
        }
        return result
    }

    private var filteredRecords: [TranslationRecord] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return baseRecords.filter { record in
            if let pair = selectedPairFilter, record.normalizedPairLabel != pair {
                return false
            }
            if !trimmed.isEmpty {
                return record.sourceText.localizedCaseInsensitiveContains(trimmed)
                    || record.translatedText.localizedCaseInsensitiveContains(trimmed)
            }
            return true
        }
    }

    private var hasActiveFilter: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedPairFilter != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    Picker("分类", selection: $selectedSegment) {
                        ForEach(Segment.allCases, id: \.self) { segment in
                            Text(segment.rawValue).tag(segment)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, TersoTheme.horizontalPadding)

                    if !availablePairs.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                filterChip(title: "全部语言", isSelected: selectedPairFilter == nil) {
                                    selectedPairFilter = nil
                                }
                                ForEach(availablePairs, id: \.self) { pair in
                                    filterChip(title: pair, isSelected: selectedPairFilter == pair) {
                                        selectedPairFilter = pair
                                    }
                                }
                            }
                            .padding(.horizontal, TersoTheme.horizontalPadding)
                        }
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, 8)
                .background(TersoTheme.pageBackground)

                if filteredRecords.isEmpty {
                    emptyStateView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(TersoTheme.pageBackground)
                } else {
                    List {
                        ForEach(filteredRecords) { record in
                            recordRow(record)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        modelContext.delete(record)
                                        try? modelContext.save()
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    Button {
                                        record.isFavorite.toggle()
                                        try? modelContext.save()
                                    } label: {
                                        Label(
                                            record.isFavorite ? "取消收藏" : "收藏",
                                            systemImage: record.isFavorite ? "star.slash" : "star.fill"
                                        )
                                    }
                                    .tint(TersoTheme.favoriteGold)
                                }
                                .contextMenu {
                                    Button {
                                        appState.loadRecordIntoCanvas(record)
                                    } label: {
                                        Label("在翻译中打开", systemImage: "arrow.uturn.left")
                                    }
                                    Button {
                                        appState.speechSynthesizer.toggleSpeak(
                                            record.translatedText,
                                            language: record.targetLanguage,
                                            identifier: record.id.uuidString
                                        )
                                    } label: {
                                        Label("朗读", systemImage: "speaker.wave.2")
                                    }
                                    Button {
                                        UIPasteboard.general.string = record.translatedText
                                        appState.showToast("已复制")
                                    } label: {
                                        Label("复制", systemImage: "doc.on.doc")
                                    }
                                    Button {
                                        record.isFavorite.toggle()
                                        try? modelContext.save()
                                    } label: {
                                        Label(record.isFavorite ? "取消收藏" : "收藏", systemImage: record.isFavorite ? "star.slash" : "star")
                                    }
                                    Button(role: .destructive) {
                                        modelContext.delete(record)
                                        try? modelContext.save()
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("词句本")
            .searchable(text: $searchQuery, prompt: "搜索原文或译文")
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
                }
            }
            .onChange(of: selectedSegment) { _, _ in
                if let selectedPairFilter, !availablePairs.contains(selectedPairFilter) {
                    self.selectedPairFilter = nil
                }
            }
        }
    }

    private func filterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? .white : .primary)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Capsule().fill(isSelected ? TersoTheme.cobalt : TersoTheme.cardSurface))
        }
        .buttonStyle(.plain)
    }

    private func recordRow(_ record: TranslationRecord) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                appState.loadRecordIntoCanvas(record)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text("\(record.sourceLanguage.shortName) → \(record.targetLanguage.shortName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(Color(.tertiaryLabel))
                        Circle()
                            .fill(record.engine.dotColor)
                            .frame(width: 5, height: 5)
                        Text(record.engine.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(record.createdAt, style: .relative)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Text(record.sourceText)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    Text(record.translatedText)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(TersoTheme.cobalt)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            VStack(spacing: 8) {
                Button {
                    record.isFavorite.toggle()
                    try? modelContext.save()
                } label: {
                    Image(systemName: record.isFavorite ? "star.fill" : "star")
                        .font(.subheadline)
                        .foregroundStyle(record.isFavorite ? TersoTheme.favoriteGold : Color(.tertiaryLabel))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(record.isFavorite ? "取消收藏" : "收藏")

                Button {
                    appState.speechSynthesizer.toggleSpeak(
                        record.translatedText,
                        language: record.targetLanguage,
                        identifier: record.id.uuidString
                    )
                } label: {
                    Image(systemName: appState.speechSynthesizer.speakingIdentifier == record.id.uuidString ? "waveform" : "speaker.wave.2")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("朗读")
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if hasActiveFilter {
            ContentUnavailableView {
                Label("没有找到匹配的记录", systemImage: "magnifyingglass")
            } description: {
                Text("换个关键词，或清除语言筛选试试。")
            } actions: {
                Button("清除筛选") {
                    searchQuery = ""
                    selectedPairFilter = nil
                }
                .buttonStyle(.borderedProminent)
                .tint(TersoTheme.cobalt)
            }
        } else if selectedSegment == .favorites {
            ContentUnavailableView(
                "还没有收藏的词句",
                systemImage: "star",
                description: Text("在译文下方点一下星标，常用表达随时翻看。")
            )
        } else {
            ContentUnavailableView(
                "还没有翻译记录",
                systemImage: "clock",
                description: Text("翻译过的句子会自动留在这里，全部仅保存在本机。")
            )
        }
    }
}
