import FoundationModels
import NaturalLanguage
import SwiftUI
import UIKit

/// Active overlay translation layer on the frozen photo screen:
/// - `.system`: pure on-device Apple `Translation` framework output (default, 0 AI blocking)
/// - `.ai`: user-triggered in-place AI re-translation on top of the original photo
enum PhotoOverlaySource: Equatable, Sendable {
    case system
    case ai
}

/// Dual-layer overlay translation store keeping system translations and on-demand AI translations
/// completely isolated so switching between "系统译文" and "AI 译文" is 0ms and lossless.
struct PhotoOverlayTranslationStore: Sendable {
    var activeSource: PhotoOverlaySource = .system
    var systemByIndex: [Int: String] = [:]
    var aiByIndex: [Int: String] = [:]

    var hasAITranslations: Bool {
        !aiByIndex.isEmpty
    }

    func displayedTranslation(at index: Int, sourceText: String) -> String? {
        let orig = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        func valid(_ candidate: String?) -> String? {
            guard let raw = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  raw.caseInsensitiveCompare(orig) != .orderedSame
            else { return nil }
            return raw
        }
        switch activeSource {
        case .system:
            return valid(systemByIndex[index])
        case .ai:
            // While AI streaming is still filling later lines, gracefully fall back to the system layer
            // so already-translated chips never flash blank.
            return valid(aiByIndex[index]) ?? valid(systemByIndex[index])
        }
    }

    mutating func resetForNewBlocks() {
        systemByIndex.removeAll()
        aiByIndex.removeAll()
        activeSource = .system
    }

    /// Toggles between `.ai` and `.system` once AI translations exist.
    /// If currently viewing original (`wasShowingOriginal == true`), activates `.ai` directly.
    @discardableResult
    mutating func toggleAISourceIfAvailable(wasShowingOriginal: Bool = false) -> PhotoOverlaySource {
        guard hasAITranslations else { return activeSource }
        if wasShowingOriginal {
            activeSource = .ai
        } else {
            activeSource = (activeSource == .ai) ? .system : .ai
        }
        return activeSource
    }
}

/// Ordered AI execution stage shared by on-demand in-place photo "AI 翻译" and "菜单识别",
/// strictly respecting the user's Settings -> 翻译顺序 (`appState.engineOrder`).
enum AIEngineStage: Equatable, Sendable {
    case cloudAI
    case appleIntelligence
}

/// Pure, unit-testable planner for visual-priority ordering, deduplication, engine priority,
/// and timeout calculation of photo AI translation & menu recognition.
struct PhotoAITranslationBatchPlan: Equatable, Sendable {
    let uniqueInputs: [String]
    let uniqueGroups: [[Int]]
}

enum PhotoAITranslationPlanner {
    static func orderedAIStages(from engineOrder: [TranslationEngine]) -> [AIEngineStage] {
        var stages: [AIEngineStage] = []
        for engine in engineOrder {
            let mapped: AIEngineStage?
            switch engine {
            case .customModel:
                mapped = .cloudAI
            case .appleIntelligence:
                mapped = .appleIntelligence
            case .systemTranslation:
                mapped = nil
            }
            if let mapped, !stages.contains(mapped) {
                stages.append(mapped)
            }
        }
        for fallback in [AIEngineStage.cloudAI, .appleIntelligence] where !stages.contains(fallback) {
            stages.append(fallback)
        }
        return stages
    }

    static func effectivePhotoAITimeout(configured: Double) -> Double {
        max(6.0, configured)
    }

    static func visualPriorityIndices(in blocks: [CameraTextBlock], filter: (Int) -> Bool) -> [Int] {
        blocks.indices.filter(filter).sorted { lhs, rhs in
            let a = blocks[lhs].normalizedRect
            let b = blocks[rhs].normalizedRect
            let scoreA = a.minY - min(0.18, a.height * 2.2)
            let scoreB = b.minY - min(0.18, b.height * 2.2)
            if abs(scoreA - scoreB) > 0.015 {
                return scoreA < scoreB
            }
            return a.minX < b.minX
        }
    }

    static func makePlan(
        blocks: [CameraTextBlock],
        hintLanguage: Locale.Language? = nil
    ) -> PhotoAITranslationBatchPlan {
        let orderedIndices = visualPriorityIndices(in: blocks) { idx in
            LocalTranslationBridge.isTranslatableOverlayText(blocks[idx].sourceText)
        }
        var uniqueInputs: [String] = []
        var uniqueGroups: [[Int]] = []
        var dedupeKeyToSlot: [String: Int] = [:]

        for idx in orderedIndices {
            let normalized = LocalTranslationBridge.normalizeAllCapsForTranslation(
                blocks[idx].sourceText,
                language: hintLanguage
            )
            let key = normalized.lowercased()
            if let slot = dedupeKeyToSlot[key] {
                uniqueGroups[slot].append(idx)
            } else {
                dedupeKeyToSlot[key] = uniqueInputs.count
                uniqueInputs.append(normalized)
                uniqueGroups.append([idx])
            }
        }
        return PhotoAITranslationBatchPlan(uniqueInputs: uniqueInputs, uniqueGroups: uniqueGroups)
    }
}

/// Frozen photo translation screen with decoupled default system translation, in-place AI translation,
/// and dedicated Menu Recognition:
/// - Default mode strictly uses on-device Vision OCR + Apple `Translation` (0ms live-camera inheritance, zero auto-AI blocking)
/// - Bottom 3-button native iOS 26 Liquid Glass bar: `原图` | `AI 翻译` (in-place on photo) | `菜单识别` (structured dish sheet)
/// - Independent dual-layer overlay state (`systemByIndex` vs `aiByIndex`) for instant 0ms comparison switching
final class CameraFrozenViewController: UIViewController, UIScrollViewDelegate, UISheetPresentationControllerDelegate {
    private let appState: AppState
    private let image: UIImage
    private let sourceLanguage: TranslationLanguage
    private let targetLanguage: TranslationLanguage
    private let initialTranslationCache: [String: String]
    private var prefetchedOCRTask: Task<[CameraTextBlock], Never>?
    private let hintedSourceLanguage: Locale.Language?
    private let initialLiveBlocks: [CameraTextBlock]

    private let scrollView = UIScrollView()
    private let imageContainer = UIView()
    private let imageView = UIImageView()
    private let ocrOverlayView = UIView()
    private let spotlightLayer = CAShapeLayer()
    private let highlightFillLayer = CAShapeLayer()
    private let highlightBorderLayer = CAShapeLayer()
    private let highlightCalloutPill: UIVisualEffectView = {
        let glass = UIGlassEffect(style: .regular)
        let view = UIVisualEffectView(effect: glass)
        view.layer.cornerRadius = 13
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        view.isHidden = true
        view.isUserInteractionEnabled = false
        return view
    }()
    private let highlightCalloutLabel = UILabel()
    private var focusedDish: MenuDishItem?
    private var focusedBox: NormalizedBox?

    private let topBar = UIView()
    private let closeButton = UIButton(type: .system)
    private let shareButton = UIButton(type: .system)
    private let bottomActionBar = UIStackView()
    private let compareButton = UIButton(type: .system)
    private let aiTranslateButton = UIButton(type: .system)
    private let menuRecognizeButton = UIButton(type: .system)
    private let missingPackButton = UIButton(type: .system)
    private let progressPill: UIVisualEffectView = {
        let glass = UIGlassEffect(style: .regular)
        let v = UIVisualEffectView(effect: glass)
        v.layer.cornerRadius = 16
        v.layer.cornerCurve = .continuous
        v.clipsToBounds = true
        v.isHidden = true
        v.isUserInteractionEnabled = false
        return v
    }()
    private let progressSpinner = UIActivityIndicatorView(style: .medium)
    private let progressLabel = UILabel()
    private var activeTranslationTask: Task<Void, Never>?
    private var activeAITranslateTask: Task<Void, Never>?
    private var fullPageOCRTask: Task<[CameraTextBlock], Never>?
    private var isFullPageOCRCompleted = false
    private var isLocalTranslating = false
    private var isAITranslating = false
    private var isDownloadingPack = false

    private var ocrBlocks: [CameraTextBlock] = []
    private var overlayStore = PhotoOverlayTranslationStore()
    private var cachedOverlayFrames: [Int: CGRect] = [:]
    private var cachedOverlayCanvasSize: CGSize = .zero
    private var activeOverlayChips: [Int: InPlaceTranslationChip] = [:]
    private var preencodedLowDetailJPEG: Data?
    private var preencodeTask: Task<Void, Never>?
    private var cloudPrewarmTask: Task<Void, Never>?
    private var sheetVC: MenuAnalysisSheetViewController?
    private var sheetNav: UINavigationController?
    private var isSheetPresented = false
    private var isShowingOriginalToggle = false
    private var isLongPressingOriginal = false
    private var missingDownloadLanguage: Locale.Language?
    private let localTranslationBridge = LocalTranslationBridge()

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    private var shouldHideOverlaysForOriginal: Bool {
        isShowingOriginalToggle || isLongPressingOriginal
    }

    init(
        appState: AppState,
        image: UIImage,
        sourceLanguage: TranslationLanguage,
        targetLanguage: TranslationLanguage,
        initialTranslationCache: [String: String] = [:],
        prefetchedOCRTask: Task<[CameraTextBlock], Never>? = nil,
        hintedSourceLanguage: Locale.Language? = nil,
        initialLiveBlocks: [CameraTextBlock] = []
    ) {
        self.appState = appState
        self.image = image
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.initialTranslationCache = initialTranslationCache
        self.prefetchedOCRTask = prefetchedOCRTask
        self.hintedSourceLanguage = hintedSourceLanguage
        self.initialLiveBlocks = initialLiveBlocks
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        localTranslationBridge.attach(to: self)
        setupCanvas()
        setupTopBar()
        setupBottomActionBar()
        seedLiveBlocksForZeroFlashIfAvailable()
        runLocalOCRAndTranslation()
        appState.refreshExchangeRatesIfNeeded()
        // Pre-resolve OAuth credentials & warm TLS/HTTP2 socket in background so tapping "AI 翻译" or "菜单识别" starts at 0ms.
        cloudPrewarmTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let creds = await self.appState.resolveOrderedAICredentials()
            guard !Task.isCancelled, let first = creds.first else { return }
            await TersoFastNetworkSession.prewarmConnection(for: first)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed {
            activeTranslationTask?.cancel()
            activeAITranslateTask?.cancel()
            fullPageOCRTask?.cancel()
            prefetchedOCRTask?.cancel()
            preencodeTask?.cancel()
            cloudPrewarmTask?.cancel()
            localTranslationBridge.cancel()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutImageCanvasIfNeeded()
    }

    // MARK: - Canvas, Top Bar & Floating Liquid Glass Button

    private func setupCanvas() {
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        imageView.image = image
        imageView.contentMode = .scaleAspectFit
        imageContainer.addSubview(imageView)

        ocrOverlayView.backgroundColor = .clear
        imageContainer.addSubview(ocrOverlayView)

        spotlightLayer.fillRule = .evenOdd
        spotlightLayer.fillColor = UIColor.black.withAlphaComponent(0.46).cgColor
        spotlightLayer.isHidden = true
        imageContainer.layer.addSublayer(spotlightLayer)

        highlightFillLayer.fillColor = TersoTheme.uiAccent.withAlphaComponent(0.24).cgColor
        highlightFillLayer.isHidden = true
        imageContainer.layer.addSublayer(highlightFillLayer)

        highlightBorderLayer.fillColor = UIColor.clear.cgColor
        highlightBorderLayer.strokeColor = TersoTheme.uiAccent.cgColor
        highlightBorderLayer.lineWidth = 2.5
        highlightBorderLayer.shadowColor = TersoTheme.uiAccent.cgColor
        highlightBorderLayer.shadowOpacity = 0.70
        highlightBorderLayer.shadowRadius = 7
        highlightBorderLayer.shadowOffset = .zero
        highlightBorderLayer.isHidden = true
        imageContainer.layer.addSublayer(highlightBorderLayer)

        highlightCalloutLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        highlightCalloutLabel.textColor = .label
        highlightCalloutLabel.textAlignment = .center
        highlightCalloutLabel.numberOfLines = 1
        highlightCalloutLabel.lineBreakMode = .byTruncatingTail
        highlightCalloutLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        highlightCalloutLabel.translatesAutoresizingMaskIntoConstraints = false
        highlightCalloutPill.contentView.addSubview(highlightCalloutLabel)
        NSLayoutConstraint.activate([
            highlightCalloutLabel.topAnchor.constraint(equalTo: highlightCalloutPill.contentView.topAnchor),
            highlightCalloutLabel.bottomAnchor.constraint(equalTo: highlightCalloutPill.contentView.bottomAnchor),
            highlightCalloutLabel.leadingAnchor.constraint(equalTo: highlightCalloutPill.contentView.leadingAnchor, constant: 10),
            highlightCalloutLabel.trailingAnchor.constraint(equalTo: highlightCalloutPill.contentView.trailingAnchor, constant: -10),
        ])
        imageContainer.addSubview(highlightCalloutPill)

        let tapToClear = UITapGestureRecognizer(target: self, action: #selector(photoBackgroundTapped))
        tapToClear.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(tapToClear)

        let longPressOriginal = UILongPressGestureRecognizer(target: self, action: #selector(handlePhotoLongPress(_:)))
        longPressOriginal.minimumPressDuration = 0.22
        longPressOriginal.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(longPressOriginal)

        scrollView.addSubview(imageContainer)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func layoutImageCanvasIfNeeded() {
        let bounds = scrollView.bounds
        guard bounds.width > 0, bounds.height > 0, image.size.width > 0, image.size.height > 0 else { return }
        guard imageContainer.bounds.size == .zero || scrollView.zoomScale == 1.0 else { return }

        let topSafe = view.safeAreaInsets.top + 64
        let bottomSafe = view.safeAreaInsets.bottom + 92
        let availableHeight = max(220, bounds.height - topSafe - bottomSafe)
        let aspect = image.size.width / image.size.height

        var width = bounds.width
        var height = width / aspect
        if !isSheetPresented && height > availableHeight {
            height = availableHeight
            width = height * aspect
        }

        let needsInitialCenter = (imageContainer.bounds.size == .zero)
        imageContainer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        imageView.frame = imageContainer.bounds
        ocrOverlayView.frame = imageContainer.bounds
        scrollView.contentSize = CGSize(width: width, height: height)

        applyPhotoRestingInsets(animated: false, forceOffset: needsInitialCenter)
        renderOCROverlays()
        if let dish = focusedDish {
            applyHighlightLayers(for: dish, box: focusedBox, animatePulse: false)
        }
    }

    private func applyPhotoRestingInsets(animated: Bool, forceOffset: Bool) {
        let bounds = scrollView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }

        let contentW = imageContainer.bounds.width * scrollView.zoomScale
        let contentH = imageContainer.bounds.height * scrollView.zoomScale
        let horizontalInset = max(0, (bounds.width - contentW) / 2)

        let topSafe = view.safeAreaInsets.top + 64
        let bottomSafe = view.safeAreaInsets.bottom + 92

        let targetInsets: UIEdgeInsets
        let targetOffset: CGPoint

        if isSheetPresented {
            // Sheet is up: lift the photo cleanly into the upper visible viewport above the medium sheet,
            // with generous bottom headroom so bottom dishes can scroll effortlessly into center.
            let upperVisibleHeight = max(160, bounds.height * 0.46 - topSafe)
            let verticalPad = max(0, (upperVisibleHeight - contentH) / 2)
            let topInset = topSafe + verticalPad
            let bottomInset = bounds.height * 0.56
            targetInsets = UIEdgeInsets(top: topInset, left: horizontalInset, bottom: bottomInset, right: horizontalInset)
            targetOffset = CGPoint(x: -horizontalInset, y: -topInset)
        } else {
            // Default centered state: vertically centered strictly between top bar and floating AI button.
            let availableH = max(160, bounds.height - topSafe - bottomSafe)
            let extraV = max(0, (availableH - contentH) / 2)
            let topInset = topSafe + extraV
            let bottomInset = bottomSafe + extraV
            targetInsets = UIEdgeInsets(top: topInset, left: horizontalInset, bottom: bottomInset, right: horizontalInset)
            targetOffset = CGPoint(x: -horizontalInset, y: -topInset)
        }

        let apply = {
            if !self.isSheetPresented && self.scrollView.zoomScale != 1.0 && animated {
                self.scrollView.zoomScale = 1.0
            }
            self.scrollView.contentInset = targetInsets
            if forceOffset || animated {
                self.scrollView.contentOffset = targetOffset
            }
        }

        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(springDuration: 0.42, bounce: 0.14, animations: apply)
        } else {
            apply()
        }
    }

    private func setupTopBar() {
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)

        closeButton.configuration = makeNativeGlassCircleConfig(symbol: "xmark")
        closeButton.accessibilityLabel = "重拍"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(closeButton)

        shareButton.configuration = makeNativeGlassCircleConfig(symbol: "square.and.arrow.up")
        shareButton.accessibilityLabel = "分享"
        shareButton.addTarget(self, action: #selector(shareTapped), for: .touchUpInside)
        shareButton.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(shareButton)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            topBar.heightAnchor.constraint(equalToConstant: 44),

            closeButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),

            shareButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            shareButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            shareButton.widthAnchor.constraint(equalToConstant: 44),
            shareButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    private func setupBottomActionBar() {
        updateCompareButtonAppearance()
        compareButton.accessibilityLabel = "切换原图与译文"
        compareButton.addTarget(self, action: #selector(compareToggleTapped), for: .touchUpInside)
        compareButton.translatesAutoresizingMaskIntoConstraints = false

        updateAITranslateButtonAppearance()
        aiTranslateButton.accessibilityIdentifier = "terso.cameraAITranslateButton"
        aiTranslateButton.accessibilityLabel = "原图 AI 翻译"
        aiTranslateButton.addTarget(self, action: #selector(aiTranslateTapped), for: .touchUpInside)
        aiTranslateButton.translatesAutoresizingMaskIntoConstraints = false

        var menuConfig = UIButton.Configuration.glass()
        menuConfig.cornerStyle = .capsule
        menuConfig.image = UIImage(systemName: "menucard")
        menuConfig.imagePadding = 5
        menuConfig.title = "菜单识别"
        menuConfig.titleLineBreakMode = .byClipping
        menuConfig.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14)
        menuConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 14, weight: .semibold)
            return out
        }
        menuRecognizeButton.configuration = menuConfig
        menuRecognizeButton.accessibilityIdentifier = "terso.cameraAnalyzeMenuButton"
        menuRecognizeButton.accessibilityLabel = "菜单识别"
        menuRecognizeButton.addTarget(self, action: #selector(analyzeMenuTapped), for: .touchUpInside)
        menuRecognizeButton.translatesAutoresizingMaskIntoConstraints = false

        bottomActionBar.axis = .horizontal
        bottomActionBar.alignment = .fill
        bottomActionBar.spacing = 10
        bottomActionBar.addArrangedSubview(compareButton)
        bottomActionBar.addArrangedSubview(aiTranslateButton)
        bottomActionBar.addArrangedSubview(menuRecognizeButton)
        bottomActionBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomActionBar)

        var missingCfg = UIButton.Configuration.glass()
        missingCfg.cornerStyle = .capsule
        missingCfg.image = UIImage(systemName: "arrow.down.circle")
        missingCfg.imagePadding = 6
        missingCfg.title = "下载离线语言包"
        missingCfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14)
        missingCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13, weight: .semibold)
            return out
        }
        missingPackButton.configuration = missingCfg
        missingPackButton.isHidden = true
        missingPackButton.addTarget(self, action: #selector(openLanguagePackSettings), for: .touchUpInside)
        missingPackButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(missingPackButton)

        progressSpinner.color = .white
        progressSpinner.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        progressLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        progressLabel.textColor = .white
        progressLabel.text = "识别中…"

        let progressStack = UIStackView(arrangedSubviews: [progressSpinner, progressLabel])
        progressStack.axis = .horizontal
        progressStack.alignment = .center
        progressStack.spacing = 6
        progressStack.translatesAutoresizingMaskIntoConstraints = false
        progressPill.contentView.addSubview(progressStack)
        progressPill.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(progressPill)

        NSLayoutConstraint.activate([
            bottomActionBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bottomActionBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 12),
            bottomActionBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),
            bottomActionBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            bottomActionBar.heightAnchor.constraint(equalToConstant: 46),

            missingPackButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            missingPackButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            progressPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            progressPill.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            progressPill.heightAnchor.constraint(equalToConstant: 32),

            progressStack.leadingAnchor.constraint(equalTo: progressPill.contentView.leadingAnchor, constant: 12),
            progressStack.trailingAnchor.constraint(equalTo: progressPill.contentView.trailingAnchor, constant: -14),
            progressStack.topAnchor.constraint(equalTo: progressPill.contentView.topAnchor),
            progressStack.bottomAnchor.constraint(equalTo: progressPill.contentView.bottomAnchor),
        ])
    }

    private func setTranslationProgress(_ text: String?) {
        if let text {
            progressLabel.text = text
            progressSpinner.startAnimating()
            progressPill.isHidden = false
            missingPackButton.isHidden = true
        } else {
            progressSpinner.stopAnimating()
            progressPill.isHidden = true
            missingPackButton.isHidden = (missingDownloadLanguage == nil || isSheetPresented)
        }
    }

    @objc private func openLanguagePackSettings() {
        guard !isDownloadingPack else { return }
        guard let lang = missingDownloadLanguage else {
            appState.openSystemSettings()
            return
        }
        // Dismiss any active menu sheet so iOS can present the system download sheet unobstructed.
        let trigger: () -> Void = { [weak self] in
            guard let self else { return }
            self.isDownloadingPack = true
            self.missingPackButton.isEnabled = false
            self.missingPackButton.configuration?.showsActivityIndicator = true
            self.localTranslationBridge.triggerLanguagePackDownload(
                source: lang,
                target: self.targetLanguage,
                from: self
            ) { [weak self] outcome in
                guard let self else { return }
                self.isDownloadingPack = false
                self.missingPackButton.isEnabled = true
                self.missingPackButton.configuration?.showsActivityIndicator = false
                switch outcome {
                case .installed:
                    self.missingDownloadLanguage = nil
                    self.missingPackButton.isHidden = true
                    self.appState.showToast("离线语言包已就绪，正在刷新译文")
                    self.runLocalOCRAndTranslation()
                case .unsupported:
                    self.missingDownloadLanguage = nil
                    self.missingPackButton.isHidden = true
                    self.appState.showToast("系统离线包暂不支持该语种，可点击底部「AI 翻译」")
                case .failedOrDismissed:
                    self.appState.showToast("可在系统设置 → 翻译 → 已下载的语言中下载")
                    self.appState.openSystemSettings()
                }
            }
        }

        if isSheetPresented {
            dismissMenuSheet()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: trigger)
        } else {
            trigger()
        }
    }

    private func makeNativeGlassCircleConfig(symbol: String) -> UIButton.Configuration {
        var config = UIButton.Configuration.glass()
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: symbol)
        return config
    }

    private func updateCompareButtonAppearance() {
        let active = isShowingOriginalToggle
        var config = active ? UIButton.Configuration.prominentGlass() : UIButton.Configuration.glass()
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: active ? "eye.fill" : "eye")
        config.imagePadding = 5
        config.title = active ? "译文" : "原图"
        config.titleLineBreakMode = .byClipping
        if active {
            config.baseBackgroundColor = TersoTheme.uiAccent
        }
        config.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 14, weight: .semibold)
            return out
        }
        compareButton.configuration = config
    }

    private func updateAITranslateButtonAppearance() {
        let showingAI = !isAITranslating
            && !isShowingOriginalToggle
            && overlayStore.hasAITranslations
            && overlayStore.activeSource == .ai

        var config = showingAI ? UIButton.Configuration.prominentGlass() : UIButton.Configuration.glass()
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: "sparkles")
        config.imagePadding = 5
        config.title = showingAI ? "AI 译文" : "AI 翻译"
        config.titleLineBreakMode = .byClipping
        config.showsActivityIndicator = isAITranslating
        if showingAI {
            config.baseBackgroundColor = TersoTheme.uiAccent
        }
        config.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 14, weight: .semibold)
            return out
        }
        aiTranslateButton.configuration = config
    }

    private func updateOverlayVisibility(animated: Bool) {
        let targetAlpha: CGFloat = shouldHideOverlaysForOriginal ? 0 : 1
        let targetOpacity: Float = shouldHideOverlaysForOriginal ? 0 : 1
        let apply = {
            self.ocrOverlayView.alpha = targetAlpha
            self.spotlightLayer.opacity = targetOpacity
            self.highlightFillLayer.opacity = targetOpacity
            self.highlightBorderLayer.opacity = targetOpacity
            self.highlightCalloutPill.alpha = targetAlpha
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.18, animations: apply)
        } else {
            apply()
        }
    }

    // MARK: - Default Pure-System OCR & Local Translation (Zero Auto-AI Blocking)

    /// 0ms shutter handoff: immediately renders already-translated live viewfinder blocks so there is
    /// zero blank flash while high-res full-page OCR finishes in the background.
    private func seedLiveBlocksForZeroFlashIfAvailable() {
        let translatedLive = initialLiveBlocks.filter { block in
            let src = block.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            let dst = block.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            return !dst.isEmpty && dst.caseInsensitiveCompare(src) != .orderedSame
        }
        guard !translatedLive.isEmpty else { return }
        ocrBlocks = translatedLive
        overlayStore.resetForNewBlocks()
        for (idx, block) in translatedLive.enumerated() {
            overlayStore.systemByIndex[idx] = block.translatedText
        }
    }

    /// Ensures full-page high-resolution OCR runs exactly once and commits `ocrBlocks` atomically on MainActor
    /// before either default system translation or on-demand "AI 翻译" proceeds.
    private func ensureFullPageOCRBlocks() async -> [CameraTextBlock] {
        if isFullPageOCRCompleted {
            return ocrBlocks
        }
        if let existingTask = fullPageOCRTask {
            return await existingTask.value
        }

        let headStart = prefetchedOCRTask
        prefetchedOCRTask = nil
        let sourceImage = image
        let srcLang = sourceLanguage
        let hintedLang = hintedSourceLanguage

        let task = Task<[CameraTextBlock], Never> { @MainActor [weak self] in
            let blocks: [CameraTextBlock]
            if let headStart {
                blocks = await headStart.value
            } else {
                blocks = await Task.detached(priority: .userInteractive) {
                    await VisionOCRService.recognizeBlocks(
                        from: sourceImage,
                        accurate: true,
                        sourceLanguage: srcLang,
                        hintedSourceLanguage: hintedLang,
                        maxBlocks: 120
                    )
                }.value
            }
            guard let self, !Task.isCancelled else { return [] }
            self.isFullPageOCRCompleted = true
            var resolved = blocks
            let preservedSource = self.overlayStore.activeSource
            self.overlayStore.resetForNewBlocks()
            self.overlayStore.activeSource = preservedSource
            for i in resolved.indices {
                let src = resolved[i].sourceText
                if let cached = self.initialTranslationCache[src]
                    ?? LocalTranslationMemoryCache.shared.lookup(
                        text: src,
                        source: self.sourceLanguage,
                        target: self.targetLanguage
                    ),
                   !cached.isEmpty,
                   cached.caseInsensitiveCompare(src) != .orderedSame {
                    resolved[i].translatedText = cached
                    self.overlayStore.systemByIndex[i] = cached
                }
            }
            self.ocrBlocks = resolved
            self.sheetVC?.updateOCRBlocks(resolved)
            self.recomputeOverlayFrames(force: true)
            self.renderOCROverlays(animateNew: false)
            return resolved
        }
        fullPageOCRTask = task
        return await task.value
    }

    private func runLocalOCRAndTranslation() {
        activeTranslationTask?.cancel()
        isLocalTranslating = true
        if !isAITranslating {
            setTranslationProgress("识别中…")
        }

        activeTranslationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isLocalTranslating = false
                if !self.isAITranslating {
                    self.setTranslationProgress(nil)
                }
            }

            let blocks = await self.ensureFullPageOCRBlocks()
            guard !Task.isCancelled else { return }

            // Zero-cost background pre-encoding of ultra-light 512px/0.42 JPEG (~22–35KB, matching detail: "low")
            // so tapping "菜单识别" uploads 3–4× faster with zero wait.
            if self.preencodedLowDetailJPEG == nil && !blocks.isEmpty {
                let sourceImage = self.image
                self.preencodeTask?.cancel()
                self.preencodeTask = Task.detached(priority: .utility) { [weak self] in
                    let data = MenuAnalysisService.lowDetailJPEGData(from: sourceImage)
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak self] in
                        self?.preencodedLowDetailJPEG = data
                        self?.sheetVC?.updatePreencodedLowDetailJPEG(data)
                    }
                }
            }
            guard !blocks.isEmpty else { return }

            // Visual-priority order: larger headings and higher-on-screen items translate & paint first.
            let uncachedIndices = PhotoAITranslationPlanner.visualPriorityIndices(in: blocks) { idx in
                let src = blocks[idx].sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
                let dst = self.overlayStore.systemByIndex[idx]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return LocalTranslationBridge.isTranslatableOverlayText(src)
                    && (dst.isEmpty || dst.caseInsensitiveCompare(src) == .orderedSame)
            }

            #if DEBUG
            let fixtureOn = self.appState.debugFixtureEnabled
            #else
            let fixtureOn = false
            #endif

            var batchResult = LocalBatchTranslationResult(
                texts: [],
                translatedCount: 0,
                missingLanguagePack: false,
                missingSourceLanguage: nil
            )

            // Pure Apple Translation framework streaming batch (ZERO automatic Cloud AI or 3B fallback).
            if !uncachedIndices.isEmpty {
                let uncachedTexts = uncachedIndices.map { blocks[$0].sourceText }
                let uncachedSnapshot = uncachedIndices
                batchResult = await self.localTranslationBridge.translate(
                    texts: uncachedTexts,
                    source: self.sourceLanguage,
                    target: self.targetLanguage,
                    timeoutPerGroupSeconds: 2.5,
                    debugFixtureEnabled: fixtureOn,
                    onPartialUpdate: { [weak self] partialTexts in
                        guard let self, !Task.isCancelled else { return }
                        var didChange = false
                        for (offset, origIdx) in uncachedSnapshot.enumerated()
                        where partialTexts.indices.contains(offset) && self.ocrBlocks.indices.contains(origIdx) {
                            let nextText = partialTexts[offset]
                            let orig = self.ocrBlocks[origIdx].sourceText
                            if !nextText.isEmpty,
                               nextText.caseInsensitiveCompare(orig) != .orderedSame,
                               self.overlayStore.systemByIndex[origIdx] != nextText {
                                self.overlayStore.systemByIndex[origIdx] = nextText
                                self.ocrBlocks[origIdx].translatedText = nextText
                                didChange = true
                            }
                        }
                        if didChange {
                            self.sheetVC?.updateOCRBlocks(self.ocrBlocks)
                            self.renderOCROverlays()
                        }
                    }
                )
                guard !Task.isCancelled else { return }

                if batchResult.texts.count == uncachedIndices.count {
                    var didChange = false
                    for (offset, origIdx) in uncachedIndices.enumerated() where self.ocrBlocks.indices.contains(origIdx) {
                        let nextText = batchResult.texts[offset]
                        let orig = self.ocrBlocks[origIdx].sourceText
                        if !nextText.isEmpty,
                           nextText.caseInsensitiveCompare(orig) != .orderedSame,
                           self.overlayStore.systemByIndex[origIdx] != nextText {
                            self.overlayStore.systemByIndex[origIdx] = nextText
                            self.ocrBlocks[origIdx].translatedText = nextText
                            didChange = true
                        }
                    }
                    if didChange {
                        self.sheetVC?.updateOCRBlocks(self.ocrBlocks)
                        self.renderOCROverlays()
                    }
                }
            }

            self.missingDownloadLanguage = batchResult.missingSourceLanguage
            if let missingLang = batchResult.missingSourceLanguage {
                let langName = LocalTranslationBridge.localizedLanguageName(for: missingLang)
                self.missingPackButton.configuration?.title = "下载\(langName)离线包"
            }
        }
    }

    // MARK: - On-Demand In-Place AI Photo Translation (Independent from Menu Recognition)

    @objc private func aiTranslateTapped() {
        // 1. Tapping while AI translation is in-flight cancels it cleanly.
        if isAITranslating {
            activeAITranslateTask?.cancel()
            activeAITranslateTask = nil
            isAITranslating = false
            if !overlayStore.hasAITranslations {
                overlayStore.activeSource = .system
            }
            setTranslationProgress(isLocalTranslating ? "识别中…" : nil)
            updateAITranslateButtonAppearance()
            renderOCROverlays(animateNew: false)
            return
        }

        // 2. Once AI translations already exist on this photo, toggle AI <-> System at 0ms.
        if overlayStore.hasAITranslations {
            TersoHaptics.light()
            let wasShowingOriginal = isShowingOriginalToggle
            if wasShowingOriginal {
                isShowingOriginalToggle = false
                updateCompareButtonAppearance()
                updateOverlayVisibility(animated: true)
            }
            overlayStore.toggleAISourceIfAvailable(wasShowingOriginal: wasShowingOriginal)
            updateAITranslateButtonAppearance()
            renderOCROverlays(animateNew: false)
            return
        }

        // 3. First trigger: stream full-page in-place AI re-translation directly onto the original photo.
        TersoHaptics.light()
        if isShowingOriginalToggle {
            isShowingOriginalToggle = false
            updateCompareButtonAppearance()
            updateOverlayVisibility(animated: true)
        }
        runOnDemandAITranslation()
    }

    private func runOnDemandAITranslation() {
        activeAITranslateTask?.cancel()
        isAITranslating = true
        overlayStore.activeSource = .ai
        updateAITranslateButtonAppearance()
        setTranslationProgress("AI 翻译中…")

        activeAITranslateTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isAITranslating = false
                self.activeAITranslateTask = nil
                self.setTranslationProgress(self.isLocalTranslating ? "识别中…" : nil)
                self.updateAITranslateButtonAppearance()
            }

            let blocks = await self.ensureFullPageOCRBlocks()
            guard !Task.isCancelled else { return }

            let plan = PhotoAITranslationPlanner.makePlan(
                blocks: blocks,
                hintLanguage: self.missingDownloadLanguage ?? self.hintedSourceLanguage
            )
            guard !plan.uniqueInputs.isEmpty else {
                self.overlayStore.activeSource = .system
                self.appState.showToast("未识别到可翻译文字")
                return
            }

            let stages = PhotoAITranslationPlanner.orderedAIStages(from: self.appState.engineOrder)
            let cloudTTFTTimeout = PhotoAITranslationPlanner.effectivePhotoAITimeout(
                configured: self.appState.aiTimeoutSeconds
            )
            let credentials = await self.appState.resolveOrderedAICredentials()
            guard !Task.isCancelled else { return }

            let cloudIsFirst = (stages.first == .cloudAI)
            var succeeded = false
            var cloudAttemptedAndFailed = false
            var lastCloudError: String?

            for stage in stages {
                if Task.isCancelled { return }
                switch stage {
                case .cloudAI:
                    guard !credentials.isEmpty else { continue }
                    let groupsSnapshot = plan.uniqueGroups
                    let ranges = TersoFastNetworkSession.splitBatchRanges(totalCount: plan.uniqueInputs.count)

                    for credential in credentials {
                        if Task.isCancelled { return }
                        self.setTranslationProgress("\(credential.badgeLabel) 翻译中…")

                        let (batchMap, chunkError): ([Int: String], String?)
                        if ranges.count > 1 {
                            let service = self.appState.customModelService
                            let targetLang = self.targetLanguage
                            (batchMap, chunkError) = await withTaskGroup(
                                of: ([Int: String], String?).self,
                                returning: ([Int: String], String?).self
                            ) { group in
                                for range in ranges {
                                    let chunk = Array(plan.uniqueInputs[range])
                                    let offsetBase = range.lowerBound
                                    group.addTask {
                                        do {
                                            let mapped = try await service.translateNumberedBatch(
                                                lines: chunk,
                                                target: targetLang,
                                                credential: credential,
                                                ttftTimeoutSeconds: cloudTTFTTimeout,
                                                onProgress: { [weak self] partialMap in
                                                    Task { @MainActor [weak self] in
                                                        guard let self, !Task.isCancelled else { return }
                                                        self.applyDeduplicatedAITranslations(
                                                            partialMap,
                                                            offsetBase: offsetBase,
                                                            groups: groupsSnapshot
                                                        )
                                                    }
                                                }
                                            )
                                            var shifted: [Int: String] = [:]
                                            for (k, v) in mapped {
                                                shifted[k + offsetBase] = v
                                            }
                                            return (shifted, nil)
                                        } catch {
                                            return ([:], error.localizedDescription)
                                        }
                                    }
                                }
                                var combined: [Int: String] = [:]
                                var firstError: String?
                                for await (part, err) in group {
                                    for (k, v) in part {
                                        combined[k] = v
                                    }
                                    if firstError == nil, let err, !err.isEmpty {
                                        firstError = err
                                    }
                                }
                                return (combined, firstError)
                            }
                        } else {
                            do {
                                let mapped = try await self.appState.customModelService.translateNumberedBatch(
                                    lines: plan.uniqueInputs,
                                    target: self.targetLanguage,
                                    credential: credential,
                                    ttftTimeoutSeconds: cloudTTFTTimeout,
                                    onProgress: { [weak self] partialMap in
                                        Task { @MainActor [weak self] in
                                            guard let self, !Task.isCancelled else { return }
                                            self.applyDeduplicatedAITranslations(
                                                partialMap,
                                                offsetBase: 0,
                                                groups: groupsSnapshot
                                            )
                                        }
                                    }
                                )
                                (batchMap, chunkError) = (mapped, nil)
                            } catch {
                                (batchMap, chunkError) = ([:], error.localizedDescription)
                            }
                        }

                        if !batchMap.isEmpty {
                            self.applyDeduplicatedAITranslations(batchMap, offsetBase: 0, groups: groupsSnapshot)
                            succeeded = true
                            break
                        } else if let chunkError, !chunkError.isEmpty {
                            lastCloudError = chunkError
                        }
                    }

                    if succeeded {
                        break
                    } else {
                        cloudAttemptedAndFailed = true
                    }

                case .appleIntelligence:
                    let model = SystemLanguageModel.default
                    guard case .available = model.availability else { continue }
                    self.setTranslationProgress("Apple 智能翻译中…")
                    let cappedCount = min(30, plan.uniqueInputs.count)
                    let cappedInputs = Array(plan.uniqueInputs.prefix(cappedCount))
                    let cappedGroups = Array(plan.uniqueGroups.prefix(cappedCount))
                    let aiMap = await Self.translateDeduplicatedLinesWithAppleIntelligence(
                        lines: cappedInputs,
                        target: self.targetLanguage,
                        onProgress: { [weak self] partialMap in
                            Task { @MainActor [weak self] in
                                guard let self, !Task.isCancelled else { return }
                                self.applyDeduplicatedAITranslations(partialMap, offsetBase: 0, groups: cappedGroups)
                            }
                        }
                    )
                    if !aiMap.isEmpty, !Task.isCancelled {
                        self.applyDeduplicatedAITranslations(aiMap, offsetBase: 0, groups: cappedGroups)
                        succeeded = true
                        if cloudIsFirst && cloudAttemptedAndFailed {
                            self.appState.showToast("云端暂不可用，已切换 Apple 智能")
                        }
                        break
                    }
                }
                if succeeded { break }
            }

            guard !Task.isCancelled else { return }
            if !self.overlayStore.hasAITranslations {
                self.overlayStore.activeSource = .system
                self.renderOCROverlays(animateNew: false)
                if credentials.isEmpty {
                    self.appState.showToast("请先在设置中配置 AI 模型或登录授权")
                } else if let lastCloudError, !lastCloudError.isEmpty {
                    self.appState.showToast(lastCloudError)
                } else {
                    self.appState.showToast("AI 翻译暂时不可用，请检查模型配置或额度")
                }
            }
        }
    }

    /// Writes on-demand AI translations ONLY into `overlayStore.aiByIndex` — never touches
    /// `systemByIndex` or `LocalTranslationMemoryCache`, keeping default pure-system mode 100% isolated.
    private func applyDeduplicatedAITranslations(_ partialMap: [Int: String], offsetBase: Int, groups: [[Int]]) {
        var didChange = false
        for (offset, rawText) in partialMap {
            let slot = offset + offsetBase
            guard groups.indices.contains(slot) else { continue }
            let clean = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            for targetIdx in groups[slot] where ocrBlocks.indices.contains(targetIdx) {
                let orig = ocrBlocks[targetIdx].sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard clean.caseInsensitiveCompare(orig) != .orderedSame else { continue }
                if overlayStore.aiByIndex[targetIdx] != clean {
                    overlayStore.aiByIndex[targetIdx] = clean
                    didChange = true
                }
            }
        }
        if didChange {
            renderOCROverlays()
        }
    }

    private nonisolated static func translateDeduplicatedLinesWithAppleIntelligence(
        lines: [String],
        target: TranslationLanguage,
        onProgress: (@Sendable ([Int: String]) -> Void)? = nil
    ) async -> [Int: String] {
        guard !lines.isEmpty else { return [:] }
        let numberedInput = lines.enumerated().map { offset, text in
            "\(offset + 1): \(text)"
        }.joined(separator: "\n")

        let instructions = """
        All numbered lines come from the same photo, sign, or menu.
        Use context across lines to translate every line naturally and concisely into \(target.displayName) (\(target.englishName)).
        Output ONLY numbered lines in the exact format "1: <translation>" (exact same count, no explanations, no markdown).
        """

        do {
            let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
            var latest = ""
            var lastEmitCount = 0
            var lastEmitTime: CFAbsoluteTime = 0
            let stream = session.streamResponse(to: numberedInput)
            for try await snapshot in stream {
                try Task.checkCancellation()
                latest = snapshot.content
                if let onProgress, let lastNL = latest.lastIndex(of: "\n") {
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastEmitTime >= 0.12 {
                        let parsed = CustomModelService.parseNumberedBatchOutput(
                            String(latest[..<lastNL]),
                            expectedCount: lines.count,
                            originalLines: lines
                        )
                        if parsed.count > lastEmitCount {
                            lastEmitCount = parsed.count
                            lastEmitTime = now
                            onProgress(parsed)
                        }
                    }
                }
            }
            return CustomModelService.parseNumberedBatchOutput(
                latest,
                expectedCount: lines.count,
                originalLines: lines
            )
        } catch {
            return [:]
        }
    }

    /// Pre-computes anti-overlap chip frames ONCE per OCR layout / canvas size change (O(N²) once instead of
    /// every 25ms streaming tick), enabling O(1) incremental view reuse in `renderOCROverlays`.
    private func recomputeOverlayFrames(force: Bool = false) {
        let size = imageContainer.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        guard force || cachedOverlayCanvasSize != size || (cachedOverlayFrames.isEmpty && !ocrBlocks.isEmpty) else {
            return
        }

        struct CandidatePatch {
            let blockIndex: Int
            var frame: CGRect
        }

        var patches: [CandidatePatch] = []
        patches.reserveCapacity(ocrBlocks.count)

        for (index, block) in ocrBlocks.enumerated() {
            let orig = block.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            let isTranslated = overlayStore.displayedTranslation(at: index, sourceText: orig) != nil
            guard isTranslated || LocalTranslationBridge.isTranslatableOverlayText(orig) else { continue }

            let rawRect = CGRect(
                x: block.normalizedRect.minX * size.width,
                y: block.normalizedRect.minY * size.height,
                width: block.normalizedRect.width * size.width,
                height: block.normalizedRect.height * size.height
            )
            guard rawRect.width >= 6, rawRect.height >= 4 else { continue }

            let padded = rawRect.insetBy(dx: -1.5, dy: -0.5)
            let clamped = CGRect(
                x: max(2, padded.minX),
                y: max(2, padded.minY),
                width: min(padded.width, size.width - max(2, padded.minX) - 2),
                height: min(padded.height, size.height - max(2, padded.minY) - 2)
            )
            patches.append(CandidatePatch(blockIndex: index, frame: clamped))
        }

        patches.sort {
            if abs($0.frame.minY - $1.frame.minY) > 2 {
                return $0.frame.minY < $1.frame.minY
            }
            return $0.frame.minX < $1.frame.minX
        }

        for i in patches.indices {
            for j in 0..<i {
                let prev = patches[j].frame
                var curr = patches[i].frame
                let xOverlap = min(prev.maxX, curr.maxX) - max(prev.minX, curr.minX)
                let yOverlap = min(prev.maxY, curr.maxY) - max(prev.minY, curr.minY)
                guard xOverlap > 1, yOverlap > -0.5 else { continue }

                let minW = max(1, min(prev.width, curr.width))
                if xOverlap / minW >= 0.25 {
                    let midY = (prev.maxY + curr.minY) / 2
                    let newPrevMaxY = max(prev.minY + 5, midY - 0.5)
                    let newCurrMinY = min(curr.maxY - 5, midY + 0.5)
                    patches[j].frame = CGRect(x: prev.minX, y: prev.minY, width: prev.width, height: max(5, newPrevMaxY - prev.minY))
                    curr = CGRect(x: curr.minX, y: newCurrMinY, width: curr.width, height: max(5, curr.maxY - newCurrMinY))
                    patches[i].frame = curr
                } else if prev.minX < curr.minX {
                    let splitX = (prev.maxX + curr.minX) / 2
                    patches[j].frame = CGRect(x: prev.minX, y: prev.minY, width: max(8, splitX - prev.minX - 1), height: prev.height)
                    patches[i].frame = CGRect(x: splitX + 1, y: curr.minY, width: max(8, curr.maxX - splitX - 1), height: curr.height)
                }
            }
        }

        var frameMap: [Int: CGRect] = [:]
        frameMap.reserveCapacity(patches.count)
        for patch in patches {
            frameMap[patch.blockIndex] = patch.frame
        }
        cachedOverlayFrames = frameMap
        cachedOverlayCanvasSize = size

        // Clear chips belonging to indices no longer in the current OCR block list.
        if force {
            for (idx, chip) in activeOverlayChips where frameMap[idx] == nil {
                chip.removeFromSuperview()
                activeOverlayChips.removeValue(forKey: idx)
            }
        }
        // Reposition surviving chips if canvas resized.
        for (idx, chip) in activeOverlayChips {
            if let nextFrame = frameMap[idx], chip.frame != nextFrame {
                chip.updateFrame(nextFrame)
            }
        }
    }

    private func renderOCROverlays(animateNew: Bool = true) {
        let size = imageContainer.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        recomputeOverlayFrames(force: false)

        // If a newly translated block's frame wasn't precomputed (e.g. skipped earlier), recompute once.
        let needsExtraFrame = ocrBlocks.indices.contains { index in
            let block = ocrBlocks[index]
            return overlayStore.displayedTranslation(at: index, sourceText: block.sourceText) != nil
                && cachedOverlayFrames[index] == nil
        }
        if needsExtraFrame {
            recomputeOverlayFrames(force: true)
        }

        let shouldAnimate = animateNew && !UIAccessibility.isReduceMotionEnabled
        for (index, block) in ocrBlocks.enumerated() {
            guard let trans = overlayStore.displayedTranslation(at: index, sourceText: block.sourceText),
                  let frame = cachedOverlayFrames[index]
            else {
                if let obsolete = activeOverlayChips.removeValue(forKey: index) {
                    obsolete.removeFromSuperview()
                }
                continue
            }

            if let existing = activeOverlayChips[index] {
                if existing.currentText != trans {
                    existing.updateText(trans)
                }
                if existing.frame != frame {
                    existing.updateFrame(frame)
                }
            } else {
                let overlay = InPlaceTranslationChip(
                    text: trans,
                    backgroundColor: UIColor(
                        red: block.backgroundRed,
                        green: block.backgroundGreen,
                        blue: block.backgroundBlue,
                        alpha: 0.94
                    ),
                    textColor: block.usesLightText ? .white : UIColor(white: 0.08, alpha: 1),
                    frame: frame
                )
                overlay.tag = index
                overlay.addTarget(self, action: #selector(ocrBlockTapped(_:)), for: .touchUpInside)
                if shouldAnimate {
                    overlay.alpha = 0
                }
                ocrOverlayView.addSubview(overlay)
                activeOverlayChips[index] = overlay
                if shouldAnimate {
                    UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                        overlay.alpha = 1
                    }
                }
            }
        }
        updateOverlayVisibility(animated: false)
    }

    @objc private func ocrBlockTapped(_ sender: UIControl) {
        guard ocrBlocks.indices.contains(sender.tag) else { return }
        let block = ocrBlocks[sender.tag]
        let displayed = overlayStore.displayedTranslation(at: sender.tag, sourceText: block.sourceText)
            ?? block.translatedText
        let alert = UIAlertController(title: displayed, message: block.sourceText, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "复制", style: .default) { [weak self] _ in
            UIPasteboard.general.string = displayed
            self?.appState.showToast("已复制")
        })
        alert.addAction(UIAlertAction(title: "朗读", style: .default) { [weak self] _ in
            guard let self else { return }
            self.appState.speechSynthesizer.toggleSpeak(displayed, language: self.targetLanguage, identifier: "camera.ocr.\(block.id)")
        })
        alert.addAction(UIAlertAction(title: "收藏", style: .default) { [weak self] _ in
            guard let self else { return }
            self.appState.saveCameraFavorite(
                sourceText: block.sourceText,
                translatedText: displayed,
                source: self.sourceLanguage,
                target: self.targetLanguage
            )
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let pop = alert.popoverPresentationController {
            pop.sourceView = sender
            pop.sourceRect = sender.bounds
        }
        (presentedViewController ?? self).present(alert, animated: true)
    }

    // MARK: - Dish Focus & Spotlight Linkage

    func focusOnDish(_ dish: MenuDishItem?, at index: Int? = nil, in allDishes: [MenuDishItem] = []) {
        guard let dish else {
            clearDishHighlight()
            return
        }

        let resolvedBox = MenuDishLocator.locateBox(
            for: dish,
            at: index,
            in: allDishes,
            ocrBlocks: ocrBlocks
        )
        guard let resolvedBox, resolvedBox.isValid else {
            // Keep clean original photo visible instead of flashing back raw AR overlays.
            focusedDish = dish
            focusedBox = nil
            spotlightLayer.isHidden = true
            highlightFillLayer.isHidden = true
            highlightBorderLayer.isHidden = true
            highlightCalloutPill.isHidden = true
            ocrOverlayView.isHidden = true
            return
        }

        focusedDish = dish
        focusedBox = resolvedBox
        ocrOverlayView.isHidden = true

        let size = imageContainer.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let clampedRect = resolvedBox.rect(in: size).insetBy(dx: -5, dy: -2).intersection(imageContainer.bounds)

        let desiredZoom: CGFloat = clampedRect.width < size.width * 0.55 ? 1.35 : 1.05
        let clampedZoom = min(scrollView.maximumZoomScale, max(scrollView.minimumZoomScale, desiredZoom))

        let topSafe = view.safeAreaInsets.top + 60
        let visibleTopHeight = max(140, view.bounds.height * 0.46 - topSafe)
        let targetVisibleMidY = topSafe + visibleTopHeight * 0.52

        let scaledCenterX = clampedRect.midX * clampedZoom
        let scaledCenterY = clampedRect.midY * clampedZoom
        let scaledContentW = size.width * clampedZoom
        let scaledContentH = size.height * clampedZoom

        let horizontalInset = max(0, (scrollView.bounds.width - scaledContentW) / 2)
        let minOffsetX = -horizontalInset
        let maxOffsetX = max(minOffsetX, scaledContentW + horizontalInset - scrollView.bounds.width)
        let desiredOffsetX = min(max(minOffsetX, scaledCenterX - scrollView.bounds.width * 0.5), maxOffsetX)

        let minOffsetY = -scrollView.contentInset.top
        let maxOffsetY = max(minOffsetY, scaledContentH + scrollView.contentInset.bottom - scrollView.bounds.height)
        let desiredOffsetY = min(max(minOffsetY, scaledCenterY - targetVisibleMidY), maxOffsetY)

        let applyCameraFocus = {
            self.scrollView.zoomScale = clampedZoom
            self.scrollView.contentOffset = CGPoint(x: desiredOffsetX, y: desiredOffsetY)
        }

        applyHighlightLayers(
            for: dish,
            box: resolvedBox,
            animatePulse: true,
            targetZoom: clampedZoom,
            targetOffsetX: desiredOffsetX
        )

        if UIAccessibility.isReduceMotionEnabled {
            applyCameraFocus()
        } else {
            UIView.animate(springDuration: 0.42, bounce: 0.14, animations: applyCameraFocus)
        }
    }

    private func applyHighlightLayers(
        for dish: MenuDishItem,
        box: NormalizedBox?,
        animatePulse: Bool,
        targetZoom: CGFloat? = nil,
        targetOffsetX: CGFloat? = nil
    ) {
        guard let box, box.isValid else { return }
        let size = imageContainer.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let clampedRect = box.rect(in: size).insetBy(dx: -5, dy: -2).intersection(imageContainer.bounds)

        let fullPath = UIBezierPath(rect: imageContainer.bounds)
        let cutout = UIBezierPath(roundedRect: clampedRect, cornerRadius: 9)
        fullPath.append(cutout)

        spotlightLayer.path = fullPath.cgPath
        spotlightLayer.isHidden = false

        highlightFillLayer.path = cutout.cgPath
        highlightFillLayer.isHidden = false

        highlightBorderLayer.path = cutout.cgPath
        highlightBorderLayer.isHidden = false

        let title = dish.translatedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            highlightCalloutLabel.text = title
            let zoom = max(1.0, targetZoom ?? scrollView.zoomScale)
            let offsetX = targetOffsetX ?? scrollView.contentOffset.x
            let screenMargin: CGFloat = 16
            let visibleMinX = max(8, (offsetX + screenMargin) / zoom)
            let visibleMaxX = min(size.width - 8, (offsetX + scrollView.bounds.width - screenMargin) / zoom)
            let maxPillW = max(72, visibleMaxX - visibleMinX)
            let fitted = highlightCalloutLabel.sizeThatFits(CGSize(width: max(40, maxPillW - 20), height: 26))
            let pillW = min(maxPillW, fitted.width + 20)
            let pillH: CGFloat = 26
            let pillX = min(max(visibleMinX, clampedRect.midX - pillW / 2), max(visibleMinX, visibleMaxX - pillW))
            let aboveY = clampedRect.minY - pillH - 6
            let pillY = aboveY >= 6 ? aboveY : min(size.height - pillH - 6, clampedRect.maxY + 6)
            highlightCalloutPill.frame = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
            highlightCalloutPill.isHidden = false
        } else {
            highlightCalloutPill.isHidden = true
        }

        if animatePulse && !UIAccessibility.isReduceMotionEnabled {
            highlightBorderLayer.removeAnimation(forKey: "tersoPulse")
            let pulse = CAKeyframeAnimation(keyPath: "lineWidth")
            pulse.values = [2.5, 4.2, 2.5]
            pulse.keyTimes = [0, 0.45, 1.0]
            pulse.duration = 0.42
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            highlightBorderLayer.add(pulse, forKey: "tersoPulse")

            highlightCalloutPill.transform = CGAffineTransform(scaleX: 0.90, y: 0.90)
            highlightCalloutPill.alpha = 0.4
            UIView.animate(springDuration: 0.34, bounce: 0.22) {
                self.highlightCalloutPill.transform = .identity
                self.highlightCalloutPill.alpha = 1
            }
        }
        updateOverlayVisibility(animated: false)
    }

    private func clearDishHighlight() {
        focusedDish = nil
        focusedBox = nil
        spotlightLayer.isHidden = true
        highlightFillLayer.isHidden = true
        highlightBorderLayer.isHidden = true
        highlightCalloutPill.isHidden = true
        ocrOverlayView.isHidden = false
    }

    @objc private func photoBackgroundTapped() {
        guard focusedDish != nil else { return }
        clearDishHighlight()
        sheetVC?.clearSelectedDish()
    }

    @objc private func handlePhotoLongPress(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            isLongPressingOriginal = true
            updateOverlayVisibility(animated: true)
        case .ended, .cancelled, .failed:
            isLongPressingOriginal = false
            updateOverlayVisibility(animated: true)
        default:
            break
        }
    }

    // MARK: - On-Demand Native Menu Sheet (Strictly Decoupled from In-Place Overlay Layers)

    @objc private func analyzeMenuTapped() {
        guard !isSheetPresented else { return }
        TersoHaptics.light()
        isSheetPresented = true
        missingPackButton.isHidden = true

        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0.0 : 0.20) {
            self.bottomActionBar.alpha = 0
            self.bottomActionBar.transform = CGAffineTransform(translationX: 0, y: 18)
        } completion: { _ in
            self.bottomActionBar.isHidden = true
        }

        // Smoothly lift the photo upward to make room for the rising native sheet.
        applyPhotoRestingInsets(animated: true, forceOffset: true)

        let sheet = MenuAnalysisSheetViewController(
            appState: appState,
            image: image,
            targetLanguage: targetLanguage,
            initialOCRBlocks: ocrBlocks,
            preencodedLowDetailJPEG: preencodedLowDetailJPEG,
            onFocusDish: { [weak self] dish, index, allDishes in
                self?.focusOnDish(dish, at: index, in: allDishes)
            },
            onOpenSettings: { [weak self] in
                guard let self else { return }
                self.dismiss(animated: true) {
                    self.appState.isSettingsPresented = true
                }
            },
            onCloseSheet: { [weak self] in
                self?.dismissMenuSheet()
            }
        )

        // Wrap in a completely transparent native UINavigationController (NO SwiftUI NavigationStack)
        // so iOS 26/27's native Liquid Glass sheet surface shines through unimpeded on `.medium()`.
        let nav = UINavigationController(rootViewController: sheet)
        nav.view.backgroundColor = .clear
        nav.view.isOpaque = false
        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithTransparentBackground()
        navAppearance.backgroundColor = .clear
        navAppearance.shadowColor = .clear
        nav.navigationBar.standardAppearance = navAppearance
        nav.navigationBar.scrollEdgeAppearance = navAppearance
        nav.navigationBar.compactAppearance = navAppearance
        nav.navigationBar.isTranslucent = true
        nav.overrideUserInterfaceStyle = view.window?.traitCollection.userInterfaceStyle ?? .unspecified
        nav.isModalInPresentation = false

        if let presenter = nav.sheetPresentationController {
            presenter.detents = [.medium(), .large()]
            presenter.selectedDetentIdentifier = .medium
            presenter.largestUndimmedDetentIdentifier = .medium
            presenter.prefersGrabberVisible = true
            presenter.prefersScrollingExpandsWhenScrolledToEdge = false
            presenter.delegate = self
        }
        sheetVC = sheet
        sheetNav = nav
        present(nav, animated: true)
    }

    private func dismissMenuSheet() {
        guard isSheetPresented else { return }
        if let presented = sheetNav ?? sheetVC {
            presented.dismiss(animated: true) { [weak self] in
                self?.handleMenuSheetClosed()
            }
        } else {
            handleMenuSheetClosed()
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        handleMenuSheetClosed()
    }

    private func handleMenuSheetClosed() {
        isSheetPresented = false
        sheetVC = nil
        sheetNav = nil
        clearDishHighlight()
        updateCompareButtonAppearance()
        updateAITranslateButtonAppearance()
        renderOCROverlays(animateNew: false)
        missingPackButton.isHidden = (missingDownloadLanguage == nil || !progressPill.isHidden)

        bottomActionBar.isHidden = false
        bottomActionBar.alpha = 0
        bottomActionBar.transform = CGAffineTransform(translationX: 0, y: 18)
        if UIAccessibility.isReduceMotionEnabled {
            bottomActionBar.alpha = 1
            bottomActionBar.transform = .identity
        } else {
            UIView.animate(springDuration: 0.36, bounce: 0.16) {
                self.bottomActionBar.alpha = 1
                self.bottomActionBar.transform = .identity
            }
        }

        // Smoothly return the photo to vertical center.
        applyPhotoRestingInsets(animated: true, forceOffset: true)
    }

    // MARK: - Top Bar Actions

    @objc private func closeTapped() {
        activeTranslationTask?.cancel()
        activeAITranslateTask?.cancel()
        fullPageOCRTask?.cancel()
        localTranslationBridge.cancel()
        appState.speechSynthesizer.stop()
        dismiss(animated: true)
    }

    @objc private func compareToggleTapped() {
        isShowingOriginalToggle.toggle()
        updateCompareButtonAppearance()
        updateAITranslateButtonAppearance()
        updateOverlayVisibility(animated: true)
    }

    @objc private func shareTapped() {
        let activity = UIActivityViewController(activityItems: [image], applicationActivities: nil)
        if let pop = activity.popoverPresentationController {
            pop.sourceView = shareButton
            pop.sourceRect = shareButton.bounds
        }
        (presentedViewController ?? self).present(activity, animated: true)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageContainer
    }
}

// MARK: - Lightweight Tappable In-Place Translation Chip (Zero Padding Bloat)

private final class InPlaceTranslationChip: UIControl {
    private let label = UILabel()
    private(set) var currentText: String

    init(text: String, backgroundColor: UIColor, textColor: UIColor, frame: CGRect) {
        self.currentText = text
        super.init(frame: frame)
        self.backgroundColor = backgroundColor
        layer.cornerRadius = min(4.0, frame.height * 0.24)
        layer.cornerCurve = .continuous
        clipsToBounds = true

        label.text = text
        label.textColor = textColor
        label.font = .systemFont(ofSize: min(max(frame.height * 0.78, 6.5), 18), weight: .semibold)
        label.textAlignment = .center
        label.numberOfLines = 1
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.50
        label.baselineAdjustment = .alignCenters
        label.lineBreakMode = .byTruncatingTail
        label.isUserInteractionEnabled = false
        label.frame = bounds.insetBy(dx: 2, dy: 0)
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(label)
    }

    func updateText(_ newText: String) {
        currentText = newText
        label.text = newText
    }

    func updateFrame(_ newFrame: CGRect) {
        frame = newFrame
        layer.cornerRadius = min(4.0, newFrame.height * 0.24)
        label.font = .systemFont(ofSize: min(max(newFrame.height * 0.78, 6.5), 18), weight: .semibold)
        label.frame = bounds.insetBy(dx: 2, dy: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Native UIKit Host for On-Demand Menu Analysis Sheet

@Observable
@MainActor
private final class MenuSheetModel {
    enum Phase: Equatable {
        case analyzing
        case result(MenuAnalysisResult)
        case failure(MenuAnalysisFailure)
    }

    var phase: Phase = .analyzing
    var isStreamingMore: Bool = false
    var ocrBlocks: [CameraTextBlock] = []
    var selectedDishID: UUID?
    var selectedCategory: String?
    var overrideCurrencyCode: String?
    var thumbnailCache: [UUID: UIImage] = [:]
}

final class MenuAnalysisSheetViewController: UIViewController {
    private let appState: AppState
    private let image: UIImage
    private let targetLanguage: TranslationLanguage
    private let model = MenuSheetModel()
    private var preencodedLowDetailJPEG: Data?
    private let onFocusDish: (MenuDishItem?, Int?, [MenuDishItem]) -> Void
    private let onOpenSettings: () -> Void
    private let onCloseSheet: () -> Void
    private var analysisTask: Task<Void, Never>?
    private let sheetTranslationBridge = LocalTranslationBridge()
    private var hasAutoFocusedFirstDish = false

    init(
        appState: AppState,
        image: UIImage,
        targetLanguage: TranslationLanguage,
        initialOCRBlocks: [CameraTextBlock],
        preencodedLowDetailJPEG: Data? = nil,
        onFocusDish: @escaping (MenuDishItem?, Int?, [MenuDishItem]) -> Void,
        onOpenSettings: @escaping () -> Void,
        onCloseSheet: @escaping () -> Void
    ) {
        self.appState = appState
        self.image = image
        self.targetLanguage = targetLanguage
        self.model.ocrBlocks = initialOCRBlocks
        self.preencodedLowDetailJPEG = preencodedLowDetailJPEG
        self.onFocusDish = onFocusDish
        self.onOpenSettings = onOpenSettings
        self.onCloseSheet = onCloseSheet
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var activeTargetCurrencyCode: String {
        model.overrideCurrencyCode ?? appState.effectiveTargetCurrencyCode(for: targetLanguage)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Keep every layer strictly transparent so iOS 26/27's native Liquid Glass sheet shows through cleanly.
        view.backgroundColor = .clear
        view.isOpaque = false
        navigationItem.largeTitleDisplayMode = .never
        updateNavigationBar()

        let root = MenuAnalysisSheetView(
            appState: appState,
            model: model,
            targetLanguage: targetLanguage,
            onRetryAnalysis: { [weak self] in self?.startAIAnalysis() },
            onOpenSettings: onOpenSettings,
            onSelectDish: { [weak self] dish, index, allDishes in
                guard let self else { return }
                self.model.selectedDishID = dish.id
                let presenter = (self.navigationController ?? self).sheetPresentationController
                if presenter?.selectedDetentIdentifier == .large {
                    presenter?.animateChanges {
                        presenter?.selectedDetentIdentifier = .medium
                    }
                }
                self.onFocusDish(dish, index, allDishes)
            }
        )

        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .clear
        host.view.isOpaque = false
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
        sheetTranslationBridge.attach(to: self)

        startAIAnalysis()
    }

    deinit {
        analysisTask?.cancel()
    }

    func updateOCRBlocks(_ blocks: [CameraTextBlock]) {
        model.ocrBlocks = blocks
    }

    func updatePreencodedLowDetailJPEG(_ data: Data?) {
        preencodedLowDetailJPEG = data
    }

    func clearSelectedDish() {
        model.selectedDishID = nil
    }

    private func updateNavigationBar() {
        switch model.phase {
        case .analyzing:
            navigationItem.title = "菜单识别"
            navigationItem.leftBarButtonItem = nil
            navigationItem.rightBarButtonItems = [
                UIBarButtonItem(title: "关闭", style: .plain, target: self, action: #selector(closeBarTapped)),
            ]
        case .failure:
            navigationItem.title = "菜单识别失败"
            navigationItem.leftBarButtonItem = nil
            navigationItem.rightBarButtonItems = [
                UIBarButtonItem(title: "关闭", style: .plain, target: self, action: #selector(closeBarTapped)),
            ]
        case .result(let result):
            if model.isStreamingMore {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                navigationItem.leftBarButtonItem = UIBarButtonItem(customView: spinner)
            } else {
                navigationItem.leftBarButtonItem = nil
            }
            if result.isMenu {
                navigationItem.title = "菜单"
                let currency = CurrencyInfo.info(for: activeTargetCurrencyCode)
                let button = UIBarButtonItem(title: currency.compactTitle, menu: makeCurrencyMenu())
                button.accessibilityLabel = "切换币种"
                navigationItem.rightBarButtonItems = [button]
            } else {
                navigationItem.title = "翻译"
                let combined = result.fallbackParagraphs.joined(separator: "\n")
                if combined.isEmpty {
                    navigationItem.rightBarButtonItems = [
                        UIBarButtonItem(title: "关闭", style: .plain, target: self, action: #selector(closeBarTapped)),
                    ]
                } else {
                    let copyItem = UIBarButtonItem(
                        image: UIImage(systemName: "doc.on.doc"),
                        primaryAction: UIAction(title: "复制") { [weak self] _ in
                            UIPasteboard.general.string = combined
                            self?.appState.showToast("已复制")
                        }
                    )
                    let speakItem = UIBarButtonItem(
                        image: UIImage(systemName: "speaker.wave.2"),
                        primaryAction: UIAction(title: "朗读") { [weak self] _ in
                            guard let self else { return }
                            self.appState.speechSynthesizer.toggleSpeak(
                                combined,
                                language: self.targetLanguage,
                                identifier: "camera.fallback"
                            )
                        }
                    )
                    navigationItem.rightBarButtonItems = [speakItem, copyItem]
                }
            }
        }
    }

    private func makeCurrencyMenu() -> UIMenu {
        let autoAction = UIAction(
            title: "自动",
            state: model.overrideCurrencyCode == nil ? .on : .off
        ) { [weak self] _ in
            guard let self else { return }
            self.model.overrideCurrencyCode = nil
            self.updateNavigationBar()
        }

        let currencyActions = CurrencyInfo.supported.map { info in
            UIAction(
                title: info.menuTitle,
                state: (activeTargetCurrencyCode == info.code && model.overrideCurrencyCode != nil) ? .on : .off
            ) { [weak self] _ in
                guard let self else { return }
                self.model.overrideCurrencyCode = info.code
                self.updateNavigationBar()
            }
        }

        return UIMenu(children: [
            UIMenu(options: .displayInline, children: [autoAction]),
            UIMenu(options: .displayInline, children: currencyActions),
        ])
    }

    @objc private func closeBarTapped() {
        analysisTask?.cancel()
        onCloseSheet()
    }

    private func startAIAnalysis() {
        analysisTask?.cancel()
        model.phase = .analyzing
        model.isStreamingMore = false
        model.selectedCategory = nil
        model.selectedDishID = nil
        hasAutoFocusedFirstDish = false
        updateNavigationBar()

        analysisTask = Task { [weak self] in
            guard let self else { return }
            let credentials = await self.appState.resolveOrderedAICredentials()
            #if DEBUG
            let fixtureOn = self.appState.debugFixtureEnabled
            #else
            let fixtureOn = false
            #endif

            let customMenuPrompt = self.appState.renderedPrompt(
                for: .menuVision,
                source: nil,
                targetLanguage: self.targetLanguage,
                includeUsageNote: false
            )

            let ocrHints: [CameraTextBlock]
            if !self.model.ocrBlocks.isEmpty {
                ocrHints = self.model.ocrBlocks
            } else {
                ocrHints = await VisionOCRService.recognizeBlocks(from: self.image, accurate: true, maxBlocks: 120)
            }

            do {
                let rawResult = try await self.appState.menuAnalysisService.analyze(
                    image: self.image,
                    targetLanguage: self.targetLanguage,
                    customPrompt: customMenuPrompt,
                    ocrHints: ocrHints,
                    preencodedLowDetailJPEG: self.preencodedLowDetailJPEG,
                    credentials: credentials,
                    engineOrder: self.appState.engineOrder,
                    debugFixtureEnabled: fixtureOn,
                    onPartialResult: { [weak self] partial in
                        Task { @MainActor [weak self] in
                            guard let self, !Task.isCancelled else { return }
                            self.applyStreamingPartialResult(partial)
                        }
                    }
                )
                guard !Task.isCancelled else { return }

                let stabilizedRaw = self.stabilizeDishIDs(incoming: rawResult)
                let result = await self.ensureDishesTranslated(stabilizedRaw, ocrHints: ocrHints)
                guard !Task.isCancelled else { return }

                var thumbs: [UUID: UIImage] = [:]
                for dish in result.dishes {
                    if let box = dish.dishImageBox, let cropped = box.cropImage(from: self.image) {
                        thumbs[dish.id] = cropped
                    }
                }
                self.model.thumbnailCache = thumbs
                self.model.isStreamingMore = false
                self.model.phase = .result(result)
                self.updateNavigationBar()
                if result.isMenu, !result.dishes.isEmpty {
                    if !self.hasAutoFocusedFirstDish || self.model.selectedDishID == nil {
                        self.hasAutoFocusedFirstDish = true
                        let first = result.dishes[0]
                        self.model.selectedDishID = first.id
                        self.onFocusDish(first, 0, result.dishes)
                    }
                }
            } catch let failure as MenuAnalysisFailure {
                guard !Task.isCancelled else { return }
                self.model.isStreamingMore = false
                self.model.phase = .failure(failure)
                self.updateNavigationBar()
            } catch {
                guard !Task.isCancelled else { return }
                self.model.isStreamingMore = false
                self.model.phase = .failure(.requestFailed("菜单识别失败"))
                self.updateNavigationBar()
            }
        }
    }

    private func applyStreamingPartialResult(_ partial: MenuAnalysisResult) {
        let stabilized = stabilizeDishIDs(incoming: partial)
        let wasAnalyzing: Bool
        if case .analyzing = model.phase {
            wasAnalyzing = true
        } else {
            wasAnalyzing = false
        }
        model.isStreamingMore = true
        model.phase = .result(stabilized)
        if wasAnalyzing {
            updateNavigationBar()
        }
        if stabilized.isMenu, !stabilized.dishes.isEmpty, !hasAutoFocusedFirstDish {
            hasAutoFocusedFirstDish = true
            let first = stabilized.dishes[0]
            model.selectedDishID = first.id
            onFocusDish(first, 0, stabilized.dishes)
        }
    }

    /// Preserves stable dish UUIDs across incremental streaming callbacks and the final post-check pass
    /// so SwiftUI rows never flicker and tapping a dish mid-stream keeps its selection highlight.
    private func stabilizeDishIDs(incoming: MenuAnalysisResult) -> MenuAnalysisResult {
        guard incoming.isMenu, !incoming.dishes.isEmpty else { return incoming }
        guard case .result(let existing) = model.phase, !existing.dishes.isEmpty else { return incoming }

        var existingByKey: [String: [UUID]] = [:]
        for dish in existing.dishes {
            let key = dish.originalName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            existingByKey[key, default: []].append(dish.id)
        }

        var consumedCount: [String: Int] = [:]
        let stableDishes: [MenuDishItem] = incoming.dishes.map { dish in
            let key = dish.originalName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let used = consumedCount[key, default: 0]
            if let ids = existingByKey[key], used < ids.count {
                consumedCount[key] = used + 1
                return MenuDishItem(
                    id: ids[used],
                    translatedName: dish.translatedName,
                    originalName: dish.originalName,
                    category: dish.category,
                    summary: dish.summary,
                    tags: dish.tags,
                    originalPrice: dish.originalPrice,
                    originalCurrency: dish.originalCurrency,
                    dishImageBox: dish.dishImageBox,
                    textBox: dish.textBox
                )
            }
            return dish
        }

        return MenuAnalysisResult(
            isMenu: incoming.isMenu,
            detectedLanguageCode: incoming.detectedLanguageCode,
            detectedCurrencyCode: incoming.detectedCurrencyCode,
            dishes: stableDishes,
            fallbackParagraphs: incoming.fallbackParagraphs,
            engineLabel: incoming.engineLabel,
            isDebugFixture: incoming.isDebugFixture
        )
    }

    /// Hard post-check guaranteeing every menu dish has a real target-language translatedName
    /// (backfilling from already-translated OCR lines first, then on-device Translation if needed)
    /// and collapsing adjacent duplicate bilingual dish rows.
    private func ensureDishesTranslated(
        _ result: MenuAnalysisResult,
        ocrHints: [CameraTextBlock]
    ) async -> MenuAnalysisResult {
        guard result.isMenu, !result.dishes.isEmpty else { return result }

        var dishes = result.dishes
        var indicesNeedingTranslation: [Int] = []

        for idx in dishes.indices {
            let dish = dishes[idx]
            let cleanOrig = MenuAnalysisParser.sanitizeDishName(dish.originalName)
            let cleanTrans = MenuAnalysisParser.sanitizeDishName(dish.translatedName)
            var resolvedTrans = cleanTrans
            let cleanCategory = MenuAnalysisParser.canonicalizeCategory(dish.category, targetLanguage: targetLanguage)

            if Self.needsTargetTranslation(resolvedTrans, original: cleanOrig, target: targetLanguage) {
                // Step 1: Instant backfill from matching OCR line's already-computed system translation.
                if let ocrMatch = Self.bestTranslatedOCRMatch(for: cleanOrig, in: ocrHints, target: targetLanguage) {
                    resolvedTrans = ocrMatch
                } else {
                    indicesNeedingTranslation.append(idx)
                }
            }

            if resolvedTrans != dish.translatedName || cleanOrig != dish.originalName || cleanCategory != dish.category {
                dishes[idx] = MenuDishItem(
                    id: dish.id,
                    translatedName: resolvedTrans,
                    originalName: cleanOrig.isEmpty ? dish.originalName : cleanOrig,
                    category: cleanCategory,
                    summary: dish.summary,
                    tags: dish.tags,
                    originalPrice: dish.originalPrice,
                    originalCurrency: dish.originalCurrency,
                    dishImageBox: dish.dishImageBox,
                    textBox: dish.textBox
                )
            }
        }

        // Step 2: Batch-translate any remaining untranslated dish names via on-device Apple Translation.
        if !indicesNeedingTranslation.isEmpty {
            let sourceTexts = indicesNeedingTranslation.map { dishes[$0].originalName }
            let batch = await sheetTranslationBridge.translate(
                texts: sourceTexts,
                source: .autoDetect,
                target: targetLanguage,
                timeoutPerGroupSeconds: 4.0
            )
            if batch.texts.count == indicesNeedingTranslation.count {
                for (offset, dishIdx) in indicesNeedingTranslation.enumerated() {
                    let translated = MenuAnalysisParser.sanitizeDishName(batch.texts[offset])
                    guard !translated.isEmpty else { continue }
                    let dish = dishes[dishIdx]
                    dishes[dishIdx] = MenuDishItem(
                        id: dish.id,
                        translatedName: translated,
                        originalName: dish.originalName,
                        category: dish.category,
                        summary: dish.summary,
                        tags: dish.tags,
                        originalPrice: dish.originalPrice,
                        originalCurrency: dish.originalCurrency,
                        dishImageBox: dish.dishImageBox,
                        textBox: dish.textBox
                    )
                }
            }
        }

        // Step 2b: Translate any remaining foreign-language category names so section headers match targetLanguage.
        let untranslatedCategories: [String] = Array(Set(dishes.compactMap { dish -> String? in
            guard let cat = dish.category,
                  Self.needsTargetTranslation(cat, original: cat, target: targetLanguage)
            else { return nil }
            return cat
        })).sorted()

        if !untranslatedCategories.isEmpty {
            let catBatch = await sheetTranslationBridge.translate(
                texts: untranslatedCategories,
                source: .autoDetect,
                target: targetLanguage,
                timeoutPerGroupSeconds: 3.0
            )
            if catBatch.texts.count == untranslatedCategories.count {
                var catMap: [String: String] = [:]
                for (offset, rawCat) in untranslatedCategories.enumerated() {
                    if let translatedCat = MenuAnalysisParser.canonicalizeCategory(
                        catBatch.texts[offset],
                        targetLanguage: targetLanguage
                    ) {
                        catMap[rawCat] = translatedCat
                    }
                }
                if !catMap.isEmpty {
                    for idx in dishes.indices {
                        let dish = dishes[idx]
                        if let cat = dish.category, let mapped = catMap[cat], mapped != cat {
                            dishes[idx] = MenuDishItem(
                                id: dish.id,
                                translatedName: dish.translatedName,
                                originalName: dish.originalName,
                                category: mapped,
                                summary: dish.summary,
                                tags: dish.tags,
                                originalPrice: dish.originalPrice,
                                originalCurrency: dish.originalCurrency,
                                dishImageBox: dish.dishImageBox,
                                textBox: dish.textBox
                            )
                        }
                    }
                }
            }
        }

        // Step 3: Deduplicate adjacent bilingual duplicate entries with identical translated names.
        var deduped: [MenuDishItem] = []
        for dish in dishes {
            if let prev = deduped.last,
               Self.normalizedCompareKey(prev.translatedName) == Self.normalizedCompareKey(dish.translatedName) {
                if prev.originalPrice == nil, dish.originalPrice != nil {
                    deduped[deduped.count - 1] = dish
                }
                continue
            }
            deduped.append(dish)
        }

        return MenuAnalysisResult(
            isMenu: result.isMenu,
            detectedLanguageCode: result.detectedLanguageCode,
            detectedCurrencyCode: result.detectedCurrencyCode,
            dishes: deduped,
            fallbackParagraphs: result.fallbackParagraphs,
            engineLabel: result.engineLabel,
            isDebugFixture: result.isDebugFixture
        )
    }

    private static func bestTranslatedOCRMatch(
        for dishName: String,
        in blocks: [CameraTextBlock],
        target: TranslationLanguage
    ) -> String? {
        let key = normalizedCompareKey(dishName)
        guard !key.isEmpty else { return nil }

        var bestText: String?
        var bestScore: Double = 0
        let dishTokens = Set(key.split(separator: " ").map(String.init))

        for block in blocks {
            let trans = MenuAnalysisParser.sanitizeDishName(block.translatedText)
            guard !trans.isEmpty,
                  !needsTargetTranslation(trans, original: block.sourceText, target: target)
            else { continue }

            let blockKey = normalizedCompareKey(block.sourceText)
            if blockKey == key {
                return trans
            }
            if blockKey.contains(key) || key.contains(blockKey) {
                let ratio = Double(min(blockKey.count, key.count)) / Double(max(1, max(blockKey.count, key.count)))
                if ratio > bestScore && ratio >= 0.6 {
                    bestScore = ratio
                    bestText = trans
                }
                continue
            }
            let blockTokens = Set(blockKey.split(separator: " ").map(String.init))
            let overlap = dishTokens.intersection(blockTokens).count
            let union = max(1, dishTokens.union(blockTokens).count)
            let score = Double(overlap) / Double(union)
            if score > bestScore && score >= 0.55 {
                bestScore = score
                bestText = trans
            }
        }
        return bestText
    }

    private static func needsTargetTranslation(
        _ translated: String,
        original: String,
        target: TranslationLanguage
    ) -> Bool {
        let trimmed = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let code = target.code.lowercased()
        if code.hasPrefix("zh") {
            let hasHan = trimmed.unicodeScalars.contains { scalar in
                (0x4E00 ... 0x9FFF).contains(scalar.value) || (0x3400 ... 0x4DBF).contains(scalar.value)
            }
            return !hasHan
        }
        if code.hasPrefix("ja") {
            let hasJapanese = trimmed.unicodeScalars.contains { scalar in
                (0x3040 ... 0x30FF).contains(scalar.value) || (0x4E00 ... 0x9FFF).contains(scalar.value)
            }
            return !hasJapanese
        }
        if code.hasPrefix("ko") {
            let hasHangul = trimmed.unicodeScalars.contains { scalar in
                (0xAC00 ... 0xD7AF).contains(scalar.value)
            }
            return !hasHangul
        }
        if code.hasPrefix("ar") {
            let hasArabic = trimmed.unicodeScalars.contains { scalar in
                (0x0600 ... 0x06FF).contains(scalar.value)
            }
            return !hasArabic
        }
        if code.hasPrefix("th") {
            let hasThai = trimmed.unicodeScalars.contains { scalar in
                (0x0E00 ... 0x0E7F).contains(scalar.value)
            }
            return !hasThai
        }
        if code.hasPrefix("ru") {
            let hasCyrillic = trimmed.unicodeScalars.contains { scalar in
                (0x0400 ... 0x04FF).contains(scalar.value)
            }
            return !hasCyrillic
        }

        return normalizedCompareKey(trimmed) == normalizedCompareKey(original)
    }

    private static func normalizedCompareKey(_ text: String) -> String {
        text
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

// MARK: - SwiftUI Sheet Body (Strictly Transparent — Hosted Inside Native UIKit UINavigationController)

private struct MenuAnalysisSheetView: View {
    @Bindable var appState: AppState
    @Bindable var model: MenuSheetModel
    let targetLanguage: TranslationLanguage
    let onRetryAnalysis: () -> Void
    let onOpenSettings: () -> Void
    let onSelectDish: (MenuDishItem, Int, [MenuDishItem]) -> Void

    private var activeTargetCurrencyCode: String {
        model.overrideCurrencyCode ?? appState.effectiveTargetCurrencyCode(for: targetLanguage)
    }

    var body: some View {
        Group {
            switch model.phase {
            case .analyzing:
                analyzingView
            case .failure(let failure):
                failureView(failure)
            case .result(let result):
                if result.isMenu {
                    menuResultView(result)
                } else {
                    nonMenuFallbackView(result)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
    }

    private var analyzingView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text("正在识别菜单…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failureView(_ failure: MenuAnalysisFailure) -> some View {
        ContentUnavailableView {
            Label(failure.errorDescription ?? "菜单识别失败", systemImage: "exclamationmark.triangle")
        } actions: {
            switch failure {
            case .missingAICredential:
                Button("去授权", action: onOpenSettings)
                    .buttonStyle(.glassProminent)
                    .tint(TersoTheme.accent)
            case .visionUnsupported:
                Button("更换模型", action: onOpenSettings)
                    .buttonStyle(.glassProminent)
                    .tint(TersoTheme.accent)
            case .requestFailed:
                HStack(spacing: 10) {
                    Button("重试", action: onRetryAnalysis)
                        .buttonStyle(.glassProminent)
                        .tint(TersoTheme.accent)
                    Button("模型配置", action: onOpenSettings)
                        .buttonStyle(.glass)
                }
            }
        }
    }

    private func nonMenuFallbackView(_ result: MenuAnalysisResult) -> some View {
        Group {
            if result.fallbackParagraphs.isEmpty {
                ContentUnavailableView("未识别到文字", systemImage: "doc.text.magnifyingglass")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(result.fallbackParagraphs.enumerated()), id: \.offset) { offset, paragraph in
                            Text(paragraph)
                                .font(.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)
                            if offset + 1 < result.fallbackParagraphs.count {
                                Divider()
                                    .opacity(0.35)
                                    .padding(.leading, 18)
                            }
                        }
                    }
                    .padding(.bottom, 24)
                }
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
        }
    }

    private func menuResultView(_ result: MenuAnalysisResult) -> some View {
        let targetCurrency = CurrencyInfo.info(for: activeTargetCurrencyCode)
        let footerText = compactAttributionText(engineLabel: result.engineLabel)
        let sections = result.groupedSections
        let categoryTitles = result.distinctCategoryTitles
        let activeCategory: String? = {
            guard let selected = model.selectedCategory, categoryTitles.contains(selected) else { return nil }
            return selected
        }()
        let visibleSections: [MenuDishSection] = {
            guard let activeCategory else { return sections }
            return sections.filter { $0.title == activeCategory }
        }()
        let dishIndexByID: [UUID: Int] = Dictionary(
            result.dishes.enumerated().map { ($0.element.id, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )

        return VStack(spacing: 0) {
            if categoryTitles.count >= 2 {
                categoryFilterBar(titles: categoryTitles, activeCategory: activeCategory)
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(visibleSections.enumerated()), id: \.element.id) { sectionOffset, section in
                        if let title = section.title {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text("\(section.dishes.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                Spacer()
                            }
                            .padding(.horizontal, 18)
                            .padding(.top, sectionOffset == 0 ? 8 : 20)
                            .padding(.bottom, 6)
                        }

                        ForEach(Array(section.dishes.enumerated()), id: \.element.id) { rowOffset, dish in
                            let isSelected = model.selectedDishID == dish.id
                            let realIndex = dishIndexByID[dish.id] ?? rowOffset
                            dishRow(
                                dish: dish,
                                index: realIndex,
                                allDishes: result.dishes,
                                resultCurrency: result.detectedCurrencyCode,
                                targetCurrency: targetCurrency
                            )
                            .padding(.horizontal, 18)
                            .padding(.vertical, 11)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(isSelected ? TersoTheme.accentSoft.opacity(0.65) : Color.clear)
                                    .padding(.horizontal, 8)
                            )

                            if rowOffset + 1 < section.dishes.count {
                                Divider()
                                    .opacity(0.35)
                                    .padding(.leading, model.thumbnailCache[dish.id] != nil ? 86 : 18)
                            }
                        }
                    }

                    if let footerText {
                        HStack {
                            Text(footerText)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Spacer()
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 14)
                        .padding(.bottom, 24)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.clear)
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .background(Color.clear)
    }

    private func categoryFilterBar(titles: [String], activeCategory: String?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                categoryFilterChip(title: "全部", isSelected: activeCategory == nil) {
                    withAnimation(.snappy(duration: 0.22)) {
                        model.selectedCategory = nil
                    }
                }
                ForEach(titles, id: \.self) { title in
                    categoryFilterChip(title: title, isSelected: activeCategory == title) {
                        withAnimation(.snappy(duration: 0.22)) {
                            model.selectedCategory = (activeCategory == title) ? nil : title
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 10)
        }
        .scrollContentBackground(.hidden)
        .background(Color.clear)
    }

    private func categoryFilterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? TersoTheme.accent : Color.secondary)
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? TersoTheme.accent.opacity(0.16) : Color.primary.opacity(0.06))
                )
        }
        .buttonStyle(.plain)
    }

    private func dishRow(
        dish: MenuDishItem,
        index: Int,
        allDishes: [MenuDishItem],
        resultCurrency: String?,
        targetCurrency: CurrencyInfo
    ) -> some View {
        let thumb = model.thumbnailCache[dish.id]
        let origCurrencyCode = dish.originalCurrency ?? resultCurrency
        let origInfo = origCurrencyCode.map { CurrencyInfo.info(for: $0) }
        let convertedAmount: Double? = {
            guard let price = dish.originalPrice, let orig = origCurrencyCode, let rates = appState.exchangeRates else {
                return nil
            }
            return rates.convert(amount: price, from: orig, to: targetCurrency.code)
        }()

        return HStack(alignment: .center, spacing: 12) {
            if let thumb {
                Image(uiImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(dish.translatedName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                if dish.originalName != dish.translatedName {
                    Text(dish.originalName)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let price = dish.originalPrice, let origInfo {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(origInfo.format(price))
                        .font(.system(size: 16, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                    if let converted = convertedAmount, origInfo.code != targetCurrency.code {
                        Text("≈ \(targetCurrency.format(converted))")
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .foregroundStyle(TersoTheme.accent)
                    }
                }
                .frame(minWidth: 72, alignment: .trailing)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectDish(dish, index, allDishes)
        }
    }

    private func compactAttributionText(engineLabel: String) -> String? {
        var parts: [String] = []
        if !engineLabel.isEmpty {
            parts.append(engineLabel)
        }
        if let rates = appState.exchangeRates {
            let day = rates.dateString.count >= 5 ? String(rates.dateString.suffix(5)) : rates.shortUpdateTime
            parts.append("\(day) 汇率")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
