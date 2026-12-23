import UIKit

/// Native UIKit language selector backed by `UITableViewController` + `UISearchController`.
final class LanguagePickerViewController: UITableViewController, UISearchResultsUpdating {
    private let languages: [TranslationLanguage]
    private let selectedLanguage: TranslationLanguage
    private let onSelect: (TranslationLanguage) -> Void

    private var filteredLanguages: [TranslationLanguage]
    private let searchController = UISearchController(searchResultsController: nil)

    init(
        title: String,
        languages: [TranslationLanguage],
        selected: TranslationLanguage,
        onSelect: @escaping (TranslationLanguage) -> Void
    ) {
        self.languages = languages
        self.filteredLanguages = languages
        self.selectedLanguage = selected
        self.onSelect = onSelect
        super.init(style: .insetGrouped)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "取消",
            style: .plain,
            target: self,
            action: #selector(closeTapped)
        )

        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "搜索语言"
        searchController.searchBar.searchTextField.accessibilityIdentifier = "terso.languageSearch"
        tableView.keyboardDismissMode = .onDrag
        tableView.topEdgeEffect.style = .soft
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true

        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "LangCell")
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    func updateSearchResults(for searchController: UISearchController) {
        let query = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            filteredLanguages = languages
        } else {
            filteredLanguages = languages.filter {
                $0.displayName.localizedCaseInsensitiveContains(query)
                    || $0.englishName.localizedCaseInsensitiveContains(query)
                    || $0.code.localizedCaseInsensitiveContains(query)
            }
        }
        tableView.reloadData()
        contentUnavailableConfiguration = filteredLanguages.isEmpty ? UIContentUnavailableConfiguration.search() : nil
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        filteredLanguages.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "LangCell", for: indexPath)
        let language = filteredLanguages[indexPath.row]

        var content = cell.defaultContentConfiguration()
        content.text = language.displayName
        content.secondaryText = language.isAutoDetect ? nil : language.englishName
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .caption1)
        cell.contentConfiguration = content
        cell.accessoryType = language == selectedLanguage ? .checkmark : .none
        cell.tintColor = TersoTheme.uiCobalt
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let language = filteredLanguages[indexPath.row]
        // Restore the source editor only after the search sheet has gone away.
        let selection = onSelect
        let sheet: UIViewController = navigationController ?? self
        sheet.dismiss(animated: true) { selection(language) }
    }
}
