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
    private let filterButton = UIButton(configuration: .plain())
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

        filterButton.showsMenuAsPrimaryAction = true
        filterButton.changesSelectionAsPrimaryAction = true
        filterButton.accessibilityLabel = "语言对筛选"
        filterButton.isHidden = true

        let headerStack = UIStackView(arrangedSubviews: [segmentedControl, filterButton])
        segmentedControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        filterButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        headerStack.alignment = .center
        headerStack.spacing = UIStackView.spacingUseSystem
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        var listConfig = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        listConfig.backgroundColor = .systemGroupedBackground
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
            fav.backgroundColor = .systemOrange
            fav.image = UIImage(systemName: record.isFavorite ? "star.slash" : "star.fill")
            return UISwipeActionsConfiguration(actions: [fav])
        }

        let layout = UICollectionViewCompositionalLayout.list(using: listConfig)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .systemGroupedBackground
        collectionView.delegate = self
        collectionView.keyboardDismissMode = .onDrag
        collectionView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(headerStack)
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            headerStack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            headerStack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),

            collectionView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 6),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, UUID> { [weak self] cell, _, recordID in
            guard let self, let record = self.recordsByID[recordID] else { return }
            let isSpeaking = self.appState.speechSynthesizer.speakingIdentifier == record.id.uuidString
            var config = cell.defaultContentConfiguration()
            let pair = "\(record.sourceLanguage.shortName) → \(record.targetLanguage.shortName)"
            let age = record.createdAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
            let engineLabel = record.engineDetail ?? record.engine.displayName
            let text = NSMutableAttributedString(
                string: "\(pair) · \(engineLabel) · \(age)\n",
                attributes: [.font: UIFont.preferredFont(forTextStyle: .caption1), .foregroundColor: UIColor.secondaryLabel]
            )
            text.append(NSAttributedString(string: record.sourceText, attributes: [.font: UIFont.preferredFont(forTextStyle: .body)]))
            config.attributedText = text
            config.textProperties.numberOfLines = 4
            config.secondaryText = record.translatedText
            config.secondaryTextProperties.numberOfLines = 2
            cell.contentConfiguration = config

            let favorite = UIButton(type: .system)
            favorite.setImage(UIImage(systemName: record.isFavorite ? "star.fill" : "star"), for: .normal)
            favorite.accessibilityLabel = record.isFavorite ? "取消收藏" : "收藏"
            favorite.tintColor = record.isFavorite ? .systemYellow : .secondaryLabel
            favorite.addAction(UIAction { [weak self] _ in
                self?.appState.toggleFavorite(record: record)
            }, for: .primaryActionTriggered)

            let speak = UIButton(type: .system)
            speak.setImage(UIImage(systemName: isSpeaking ? "waveform" : "speaker.wave.2"), for: .normal)
            speak.accessibilityLabel = isSpeaking ? "停止朗读" : "朗读"
            speak.addAction(UIAction { [weak self] _ in
                self?.appState.speechSynthesizer.toggleSpeak(
                    record.translatedText, language: record.targetLanguage, identifier: record.id.uuidString
                )
            }, for: .primaryActionTriggered)

            cell.accessories = [favorite, speak].map { button in
                button.frame.size = CGSize(width: 44, height: 44)
                return .customView(configuration: .init(customView: button, placement: .trailing()))
            }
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
        updateFilterMenu(pairs: pairs)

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

    private func updateFilterMenu(pairs: [String]) {
        filterButton.isHidden = pairs.isEmpty
        let options: [String?] = [nil] + pairs.map { Optional($0) }
        let actions = options.map { pair in
            UIAction(title: pair ?? "全部", state: selectedPairFilter == pair ? .on : .off) { [weak self] _ in
                self?.selectedPairFilter = pair
                self?.applyFilters()
            }
        }
        filterButton.menu = UIMenu(title: "语言对", options: .singleSelection, children: actions)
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
