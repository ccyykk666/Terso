import SwiftUI
import UIKit

final class PhrasebookViewController: UIViewController {
    private enum Segment: Int {
        case history = 0
        case favorites = 1
    }

    private let appState: AppState
    private let observer = StateObserver()

    private let searchController = UISearchController(searchResultsController: nil)
    private let segmentedControl = UISegmentedControl(items: ["全部", "收藏"])
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, UUID>!

    private struct RowState: Equatable {
        let sourceText: String
        let translatedText: String
        let isFavorite: Bool
        let isSpeaking: Bool
    }

    private var allRecords: [TranslationRecord] = []
    private var filteredRecords: [TranslationRecord] = []
    private var recordsByID: [UUID: TranslationRecord] = [:]
    private var renderedRowStates: [UUID: RowState] = [:]
    private var selectedSegment: Segment = .history
    private var searchQuery: String = ""

    init(appState: AppState) {
        self.appState = appState
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "历史"
        navigationItem.largeTitleDisplayMode = .always
        view.backgroundColor = .systemGroupedBackground

        setupNavigation()
        setupControlsAndCollection()
        bindState()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadFromStore()
    }

    private func setupNavigation() {
        let settingsItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis"),
            style: .plain,
            target: self,
            action: #selector(openSettingsTapped)
        )
        settingsItem.accessibilityLabel = "设置"
        navigationItem.rightBarButtonItem = settingsItem

        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "搜索"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
    }

    private func setupControlsAndCollection() {
        segmentedControl.selectedSegmentIndex = 0
        segmentedControl.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)
        segmentedControl.translatesAutoresizingMaskIntoConstraints = false

        var listConfig = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        listConfig.backgroundColor = .systemGroupedBackground
        listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self, let record = self.record(at: indexPath) else { return nil }
            let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
                TersoHaptics.warning()
                self?.appState.deleteRecord(record)
                done(true)
            }
            delete.image = UIImage(systemName: "trash")
            return UISwipeActionsConfiguration(actions: [delete])
        }
        listConfig.leadingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self, let record = self.record(at: indexPath) else { return nil }
            let fav = UIContextualAction(style: .normal, title: record.isFavorite ? "取消收藏" : "收藏") { [weak self] _, _, done in
                TersoHaptics.light()
                self?.appState.toggleFavorite(record: record)
                done(true)
            }
            fav.backgroundColor = .systemOrange
            fav.image = UIImage(systemName: record.isFavorite ? "star.slash" : "star.fill")
            return UISwipeActionsConfiguration(actions: [fav])
        }

        let layout = UICollectionViewCompositionalLayout { _, layoutEnvironment in
            let section = NSCollectionLayoutSection.list(using: listConfig, layoutEnvironment: layoutEnvironment)
            section.contentInsets.top = 10
            return section
        }
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .systemGroupedBackground
        collectionView.topEdgeEffect.style = .soft
        collectionView.delegate = self
        collectionView.keyboardDismissMode = .onDrag
        collectionView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(segmentedControl)
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            segmentedControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 2),
            segmentedControl.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            segmentedControl.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),

            collectionView.topAnchor.constraint(equalTo: segmentedControl.bottomAnchor, constant: 2),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, UUID> { [weak self] cell, _, recordID in
            guard let self, let record = self.recordsByID[recordID] else { return }
            let isSpeaking = self.appState.speechSynthesizer.speakingIdentifier == record.id.uuidString
            let pair = "\(record.sourceLanguage.shortName) → \(record.targetLanguage.shortName)"
            let age = record.createdAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))

            cell.accessories = []
            cell.contentConfiguration = UIHostingConfiguration {
                HistoryRecordRowView(
                    sourceText: record.sourceText,
                    translatedText: record.translatedText,
                    pairText: pair,
                    timeText: age,
                    isFavorite: record.isFavorite,
                    isSpeaking: isSpeaking,
                    onToggleFavorite: { [weak self] in
                        TersoHaptics.light()
                        self?.appState.toggleFavorite(record: record)
                    },
                    onToggleSpeak: { [weak self] in
                        self?.appState.speechSynthesizer.toggleSpeak(
                            record.translatedText,
                            language: record.targetLanguage,
                            identifier: record.id.uuidString
                        )
                    }
                )
            }
            .margins(.horizontal, 16)
            .margins(.vertical, 12)
        }

        dataSource = UICollectionViewDiffableDataSource<Int, UUID>(collectionView: collectionView) { collectionView, indexPath, recordID in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: recordID)
        }
    }

    private func bindState() {
        observer.start { [weak self] in
            guard let self else { return }
            _ = self.appState.phrasebookVersion
            _ = self.appState.speechSynthesizer.speakingIdentifier
            self.reloadFromStore()
        }
    }

    private func reloadFromStore() {
        allRecords = appState.fetchAllRecords()
        recordsByID = Dictionary(uniqueKeysWithValues: allRecords.map { ($0.id, $0) })
        applyFilters()
    }

    private func applyFilters(animated: Bool = true) {
        let base: [TranslationRecord] = switch selectedSegment {
        case .history: allRecords
        case .favorites: allRecords.filter(\.isFavorite)
        }

        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        filteredRecords = base.filter { record in
            if !query.isEmpty {
                return record.sourceText.localizedCaseInsensitiveContains(query)
                    || record.translatedText.localizedCaseInsensitiveContains(query)
            }
            return true
        }

        let previousIDs = dataSource.snapshot().itemIdentifiers
        let newIDs = filteredRecords.map(\.id)
        let speakingID = appState.speechSynthesizer.speakingIdentifier
        var nextStates: [UUID: RowState] = [:]
        var changedIDs: [UUID] = []
        let previousIDSet = Set(previousIDs)

        for record in filteredRecords {
            let state = RowState(
                sourceText: record.sourceText,
                translatedText: record.translatedText,
                isFavorite: record.isFavorite,
                isSpeaking: speakingID == record.id.uuidString
            )
            nextStates[record.id] = state
            if previousIDSet.contains(record.id), renderedRowStates[record.id] != state {
                changedIDs.append(record.id)
            }
        }
        renderedRowStates = nextStates

        let membershipChanged = (newIDs != previousIDs)
        var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
        if !newIDs.isEmpty {
            snapshot.appendSections([0])
            snapshot.appendItems(newIDs, toSection: 0)
            if !changedIDs.isEmpty {
                snapshot.reconfigureItems(changedIDs)
            }
        }
        let shouldAnimate = animated && membershipChanged && !UIAccessibility.isReduceMotionEnabled
        dataSource.apply(snapshot, animatingDifferences: shouldAnimate)
        updateEmptyState()
    }

    private func updateEmptyState() {
        guard filteredRecords.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }

        let hasFilter = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var config = UIContentUnavailableConfiguration.empty()
        if hasFilter {
            config.image = UIImage(systemName: "magnifyingglass")
            config.text = "无结果"
            var buttonConfig = UIButton.Configuration.prominentGlass()
            buttonConfig.title = "清除搜索"
            config.button = buttonConfig
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in
                self?.searchController.searchBar.text = ""
                self?.searchQuery = ""
                self?.applyFilters()
            }
        } else if selectedSegment == .favorites {
            config.image = UIImage(systemName: "star")
            config.text = "暂无收藏"
        } else {
            config.image = UIImage(systemName: "clock")
            config.text = "暂无历史"
        }
        contentUnavailableConfiguration = config
    }

    private func record(at indexPath: IndexPath) -> TranslationRecord? {
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return recordsByID[id]
    }

    // MARK: - Actions

    @objc private func openSettingsTapped() {
        appState.shouldOpenAddModelInSettings = false
        appState.isSettingsPresented = true
    }

    @objc private func segmentChanged() {
        TersoHaptics.selection()
        selectedSegment = Segment(rawValue: segmentedControl.selectedSegmentIndex) ?? .history
        applyFilters()
    }
}

// MARK: - Search & Collection Delegates

extension PhrasebookViewController: UISearchResultsUpdating, UICollectionViewDelegate {
    func updateSearchResults(for searchController: UISearchController) {
        searchQuery = searchController.searchBar.text ?? ""
        applyFilters()
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let record = record(at: indexPath) else { return }
        appState.loadRecordIntoCanvas(record)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first, let record = record(at: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let open = UIAction(title: "打开", image: UIImage(systemName: "arrow.uturn.left")) { [weak self] _ in
                self?.appState.loadRecordIntoCanvas(record)
            }
            let speak = UIAction(title: "朗读", image: UIImage(systemName: "speaker.wave.2")) { [weak self] _ in
                self?.appState.speechSynthesizer.toggleSpeak(
                    record.translatedText,
                    language: record.targetLanguage,
                    identifier: record.id.uuidString
                )
            }
            let copy = UIAction(title: "复制", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                TersoHaptics.light()
                UIPasteboard.general.string = record.translatedText
                self?.appState.showToast("已复制")
            }
            let fav = UIAction(
                title: record.isFavorite ? "取消收藏" : "收藏",
                image: UIImage(systemName: record.isFavorite ? "star.slash" : "star")
            ) { [weak self] _ in
                TersoHaptics.light()
                self?.appState.toggleFavorite(record: record)
            }
            let delete = UIAction(
                title: "删除",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                TersoHaptics.warning()
                self?.appState.deleteRecord(record)
            }
            return UIMenu(children: [open, speak, copy, fav, delete])
        }
    }
}

private struct HistoryRecordRowView: View {
    let sourceText: String
    let translatedText: String
    let pairText: String
    let timeText: String
    let isFavorite: Bool
    let isSpeaking: Bool
    let onToggleFavorite: () -> Void
    let onToggleSpeak: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(sourceText)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(timeText)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize()
            }

            Text(translatedText)
                .font(.body)
                .foregroundStyle(TersoTheme.accent)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(alignment: .center, spacing: 8) {
                Text(pairText)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    Button(action: onToggleFavorite) {
                        Image(systemName: isFavorite ? "star.fill" : "star")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(isFavorite ? Color.yellow : Color(uiColor: .tertiaryLabel))
                            .frame(width: 32, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isFavorite ? "取消收藏" : "收藏")

                    Button(action: onToggleSpeak) {
                        Image(systemName: isSpeaking ? "waveform" : "speaker.wave.2")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(isSpeaking ? TersoTheme.accent : Color(uiColor: .secondaryLabel))
                            .frame(width: 32, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isSpeaking ? "停止朗读" : "朗读")
                }
            }
            .padding(.top, 2)
        }
    }
}
