import SwiftUI
import UIKit

/// Native UIKit Phrasebook screen built on `UICollectionView` (`.insetGrouped` list layout),
/// `UISearchController`, `UISegmentedControl`, `UIHostingConfiguration` cells, native swipe actions,
/// native context menus, and minimal `UIContentUnavailableConfiguration` empty states.
final class PhrasebookViewController: UIViewController {
    private enum Segment: Int {
        case history = 0
        case favorites = 1
    }

    private let appState: AppState
    private let observer = StateObserver()

    private let searchController = UISearchController(searchResultsController: nil)
    private let segmentedControl = UISegmentedControl(items: ["历史", "收藏"])
    private let filterScrollView = UIScrollView()
    private let filterStack = UIStackView()
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, UUID>!

    private var allRecords: [TranslationRecord] = []
    private var filteredRecords: [TranslationRecord] = []
    private var recordsByID: [UUID: TranslationRecord] = [:]
    private var selectedSegment: Segment = .history
    private var selectedPairFilter: String?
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
        title = "词句本"
        navigationItem.largeTitleDisplayMode = .always
        view.backgroundColor = TersoTheme.uiPageBackground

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
            image: UIImage(systemName: "gearshape"),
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

        filterScrollView.showsHorizontalScrollIndicator = false
        filterScrollView.alwaysBounceHorizontal = true
        filterScrollView.isHidden = true
        filterScrollView.translatesAutoresizingMaskIntoConstraints = false
        filterScrollView.heightAnchor.constraint(equalToConstant: 34).isActive = true

        filterStack.axis = .horizontal
        filterStack.spacing = 8
        filterStack.translatesAutoresizingMaskIntoConstraints = false
        filterScrollView.addSubview(filterStack)
        NSLayoutConstraint.activate([
            filterStack.topAnchor.constraint(equalTo: filterScrollView.contentLayoutGuide.topAnchor),
            filterStack.bottomAnchor.constraint(equalTo: filterScrollView.contentLayoutGuide.bottomAnchor),
            filterStack.leadingAnchor.constraint(equalTo: filterScrollView.contentLayoutGuide.leadingAnchor, constant: TersoTheme.horizontalPadding),
            filterStack.trailingAnchor.constraint(equalTo: filterScrollView.contentLayoutGuide.trailingAnchor, constant: -TersoTheme.horizontalPadding),
            filterStack.heightAnchor.constraint(equalTo: filterScrollView.frameLayoutGuide.heightAnchor),
        ])

        let segWrapper = UIView()
        segmentedControl.translatesAutoresizingMaskIntoConstraints = false
        segWrapper.addSubview(segmentedControl)
        NSLayoutConstraint.activate([
            segmentedControl.topAnchor.constraint(equalTo: segWrapper.topAnchor),
            segmentedControl.bottomAnchor.constraint(equalTo: segWrapper.bottomAnchor),
            segmentedControl.leadingAnchor.constraint(equalTo: segWrapper.leadingAnchor, constant: TersoTheme.horizontalPadding),
            segmentedControl.trailingAnchor.constraint(equalTo: segWrapper.trailingAnchor, constant: -TersoTheme.horizontalPadding),
        ])

        let headerStack = UIStackView(arrangedSubviews: [segWrapper, filterScrollView])
        headerStack.axis = .vertical
        headerStack.spacing = 10
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        var listConfig = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        listConfig.backgroundColor = TersoTheme.uiPageBackground
        listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self, let record = self.record(at: indexPath) else { return nil }
            let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
                self?.appState.deleteRecord(record)
                done(true)
            }
            delete.image = UIImage(systemName: "trash")
            return UISwipeActionsConfiguration(actions: [delete])
        }
        listConfig.leadingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self, let record = self.record(at: indexPath) else { return nil }
            let fav = UIContextualAction(style: .normal, title: record.isFavorite ? "取消收藏" : "收藏") { [weak self] _, _, done in
                self?.appState.toggleFavorite(record: record)
                done(true)
            }
            fav.backgroundColor = TersoTheme.uiFavoriteGold
            fav.image = UIImage(systemName: record.isFavorite ? "star.slash" : "star.fill")
            return UISwipeActionsConfiguration(actions: [fav])
        }

        let layout = UICollectionViewCompositionalLayout.list(using: listConfig)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = TersoTheme.uiPageBackground
        collectionView.delegate = self
        collectionView.keyboardDismissMode = .onDrag
        collectionView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(headerStack)
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            headerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            collectionView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 6),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, UUID> { [weak self] cell, _, recordID in
            guard let self, let record = self.recordsByID[recordID] else { return }
            let isSpeaking = self.appState.speechSynthesizer.speakingIdentifier == record.id.uuidString
            cell.contentConfiguration = UIHostingConfiguration {
                PhrasebookRowContent(
                    record: record,
                    isSpeaking: isSpeaking,
                    onToggleFavorite: { [weak self] in
                        self?.appState.toggleFavorite(record: record)
                    },
                    onSpeak: { [weak self] in
                        self?.appState.speechSynthesizer.toggleSpeak(
                            record.translatedText,
                            language: record.targetLanguage,
                            identifier: record.id.uuidString
                        )
                    }
                )
            }
            .margins(.horizontal, 14)
            .margins(.vertical, 10)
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

    private func applyFilters() {
        let base: [TranslationRecord] = switch selectedSegment {
        case .history: allRecords
        case .favorites: allRecords.filter(\.isFavorite)
        }

        var seen = Set<String>()
        var pairs: [String] = []
        for item in base {
            let key = item.normalizedPairLabel
            if seen.insert(key).inserted {
                pairs.append(key)
            }
        }
        if let active = selectedPairFilter, !pairs.contains(active) {
            selectedPairFilter = nil
        }
        rebuildFilterChips(pairs: pairs)

        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        filteredRecords = base.filter { record in
            if let pair = selectedPairFilter, record.normalizedPairLabel != pair {
                return false
            }
            if !query.isEmpty {
                return record.sourceText.localizedCaseInsensitiveContains(query)
                    || record.translatedText.localizedCaseInsensitiveContains(query)
            }
            return true
        }

        var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
        if !filteredRecords.isEmpty {
            snapshot.appendSections([0])
            snapshot.appendItems(filteredRecords.map(\.id), toSection: 0)
            snapshot.reconfigureItems(filteredRecords.map(\.id))
        }
        dataSource.apply(snapshot, animatingDifferences: false)
        updateEmptyState()
    }

    private func rebuildFilterChips(pairs: [String]) {
        filterStack.arrangedSubviews.forEach { view in
            filterStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard !pairs.isEmpty else {
            filterScrollView.isHidden = true
            return
        }
        filterScrollView.isHidden = false

        filterStack.addArrangedSubview(makeChipButton(title: "全部", isSelected: selectedPairFilter == nil) { [weak self] in
            self?.selectedPairFilter = nil
            self?.applyFilters()
        })
        for pair in pairs {
            filterStack.addArrangedSubview(makeChipButton(title: pair, isSelected: selectedPairFilter == pair) { [weak self] in
                self?.selectedPairFilter = pair
                self?.applyFilters()
            })
        }
    }

    private func makeChipButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.filled()
        var attributed = AttributedString(title)
        attributed.font = .preferredFont(forTextStyle: .footnote).withWeight(isSelected ? .semibold : .medium)
        config.attributedTitle = attributed
        config.baseForegroundColor = isSelected ? .white : .label
        config.baseBackgroundColor = isSelected ? TersoTheme.uiCobalt : TersoTheme.uiCardSurface
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)

        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        return button
    }

    private func updateEmptyState() {
        guard filteredRecords.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }

        let hasFilter = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedPairFilter != nil
        var config = UIContentUnavailableConfiguration.empty()
        if hasFilter {
            config.image = UIImage(systemName: "magnifyingglass")
            config.text = "无结果"
            var buttonConfig = UIButton.Configuration.filled()
            buttonConfig.title = "清除筛选"
            buttonConfig.baseBackgroundColor = TersoTheme.uiCobalt
            buttonConfig.cornerStyle = .capsule
            config.button = buttonConfig
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in
                self?.searchController.searchBar.text = ""
                self?.searchQuery = ""
                self?.selectedPairFilter = nil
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
                UIPasteboard.general.string = record.translatedText
                self?.appState.showToast("已复制")
            }
            let fav = UIAction(
                title: record.isFavorite ? "取消收藏" : "收藏",
                image: UIImage(systemName: record.isFavorite ? "star.slash" : "star")
            ) { [weak self] _ in
                self?.appState.toggleFavorite(record: record)
            }
            let delete = UIAction(
                title: "删除",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.appState.deleteRecord(record)
            }
            return UIMenu(children: [open, speak, copy, fav, delete])
        }
    }
}

// MARK: - Embedded SwiftUI Row via UIHostingConfiguration

private struct PhrasebookRowContent: View {
    let record: TranslationRecord
    let isSpeaking: Bool
    let onToggleFavorite: () -> Void
    let onSpeak: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("\(record.sourceLanguage.shortName) → \(record.targetLanguage.shortName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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

            VStack(spacing: 8) {
                Button(action: onToggleFavorite) {
                    Image(systemName: record.isFavorite ? "star.fill" : "star")
                        .font(.subheadline)
                        .foregroundStyle(record.isFavorite ? TersoTheme.favoriteGold : Color(.tertiaryLabel))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(record.isFavorite ? "取消收藏" : "收藏")

                Button(action: onSpeak) {
                    Image(systemName: isSpeaking ? "waveform" : "speaker.wave.2")
                        .font(.caption)
                        .foregroundStyle(isSpeaking ? TersoTheme.cobalt : .secondary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("朗读")
            }
        }
    }
}
