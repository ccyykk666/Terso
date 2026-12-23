import SwiftUI
import UIKit

/// Frozen photo review controller with zoom/pan, press-and-hold original comparison,
/// tappable local OCR overlays, dish bounding-box spotlighting, and a native 3-detent
/// `UISheetPresentationController` for on-demand AI menu parsing & order building.
final class CameraFrozenViewController: UIViewController, UIScrollViewDelegate {
    private let appState: AppState
    private let image: UIImage
    private let sourceLanguage: TranslationLanguage
    private let targetLanguage: TranslationLanguage

    private let scrollView = UIScrollView()
    private let imageContainer = UIView()
    private let imageView = UIImageView()
    private let ocrOverlayView = UIView()
    private let spotlightLayer = CAShapeLayer()
    private let highlightFillLayer = CAShapeLayer()
    private let highlightBorderLayer = CAShapeLayer()
    private let highlightCalloutLabel = UILabel()
    private var focusedDish: MenuDishItem?
    private var focusedBox: NormalizedBox?

    private let topBar = UIView()
    private let closeButton = UIButton(type: .system)
    private let compareButton = UIButton(type: .system)
    private let shareButton = UIButton(type: .system)

    private var ocrBlocks: [CameraTextBlock] = []
    private var sheetVC: MenuAnalysisSheetViewController?
    private var didPresentSheet = false
    private let localTranslationBridge = LocalTranslationBridge()

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    init(
        appState: AppState,
        image: UIImage,
        sourceLanguage: TranslationLanguage,
        targetLanguage: TranslationLanguage
    ) {
        self.appState = appState
        self.image = image
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        localTranslationBridge.attach(to: self)
        setupCanvas()
        setupTopBar()
        runLocalOCRAndTranslation()
        appState.refreshExchangeRatesIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutImageCanvasIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !didPresentSheet {
            didPresentSheet = true
            presentMenuSheet()
        }
    }

    // MARK: - Canvas & Top Bar

    private func setupCanvas() {
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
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
        highlightCalloutLabel.textColor = .white
        highlightCalloutLabel.backgroundColor = UIColor(white: 0.08, alpha: 0.88)
        highlightCalloutLabel.textAlignment = .center
        highlightCalloutLabel.layer.cornerRadius = 11
        highlightCalloutLabel.layer.cornerCurve = .continuous
        highlightCalloutLabel.layer.masksToBounds = true
        highlightCalloutLabel.layer.borderWidth = 0.75
        highlightCalloutLabel.layer.borderColor = TersoTheme.uiAccent.withAlphaComponent(0.85).cgColor
        highlightCalloutLabel.isHidden = true
        highlightCalloutLabel.isUserInteractionEnabled = false
        imageContainer.addSubview(highlightCalloutLabel)

        let tapToClear = UITapGestureRecognizer(target: self, action: #selector(photoBackgroundTapped))
        tapToClear.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(tapToClear)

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

        let aspect = image.size.width / image.size.height
        let width = bounds.width
        let height = width / aspect
        let topInset = view.safeAreaInsets.top + 56
        let bottomSheetHeadroom = bounds.height * 0.54

        imageContainer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        imageView.frame = imageContainer.bounds
        ocrOverlayView.frame = imageContainer.bounds
        scrollView.contentSize = CGSize(width: width, height: height)
        scrollView.contentInset = UIEdgeInsets(top: topInset, left: 0, bottom: bottomSheetHeadroom, right: 0)
        if scrollView.contentOffset.y == 0 {
            scrollView.contentOffset = CGPoint(x: 0, y: -topInset)
        }
        renderOCROverlays()
        if let dish = focusedDish {
            applyHighlightLayers(for: dish, box: focusedBox, animatePulse: false)
        }
    }

    private func setupTopBar() {
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)

        closeButton.configuration = makeGlassIconConfig(symbol: "xmark")
        closeButton.accessibilityLabel = "重拍"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(closeButton)

        var compareConfig = UIButton.Configuration.filled()
        compareConfig.baseBackgroundColor = UIColor.black.withAlphaComponent(0.55)
        compareConfig.baseForegroundColor = .white
        compareConfig.cornerStyle = .capsule
        compareConfig.image = UIImage(systemName: "eye")
        compareConfig.imagePadding = 6
        compareConfig.title = "原图"
        compareConfig.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        compareButton.configuration = compareConfig
        compareButton.accessibilityLabel = "按住看原图"
        compareButton.addTarget(self, action: #selector(compareTouchDown), for: .touchDown)
        compareButton.addTarget(self, action: #selector(compareTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        compareButton.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(compareButton)

        shareButton.configuration = makeGlassIconConfig(symbol: "square.and.arrow.up")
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

            compareButton.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            compareButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            compareButton.heightAnchor.constraint(equalToConstant: 36),

            shareButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            shareButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            shareButton.widthAnchor.constraint(equalToConstant: 44),
            shareButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    private func makeGlassIconConfig(symbol: String) -> UIButton.Configuration {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = UIColor.black.withAlphaComponent(0.55)
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: symbol)
        return config
    }

    // MARK: - Local OCR & On-Device Translation

    private func runLocalOCRAndTranslation() {
        Task { [weak self] in
            guard let self else { return }
            let blocks = await VisionOCRService.recognizeBlocks(from: self.image, accurate: true, maxBlocks: 28)
            self.ocrBlocks = blocks
            self.sheetVC?.updateOCRBlocks(blocks, statusNote: blocks.isEmpty ? "未识别到文字" : "翻译中…")
            guard !blocks.isEmpty else { return }

            #if DEBUG
            let fixtureOn = self.appState.debugFixtureEnabled
            #else
            let fixtureOn = false
            #endif

            let batchResult = await self.localTranslationBridge.translate(
                texts: blocks.map(\.sourceText),
                source: self.sourceLanguage,
                target: self.targetLanguage,
                timeoutPerGroupSeconds: 4.0,
                debugFixtureEnabled: fixtureOn
            )

            var resolved = blocks
            if batchResult.texts.count == blocks.count {
                for i in blocks.indices {
                    resolved[i].translatedText = batchResult.texts[i]
                }
            }
            self.ocrBlocks = resolved
            self.renderOCROverlays()
            if batchResult.missingLanguagePack {
                self.sheetVC?.updateOCRBlocks(resolved, statusNote: "缺少离线语言包，可点 AI 解析")
            } else {
                self.sheetVC?.updateOCRBlocks(resolved, statusNote: nil)
            }
        }
    }

    private func renderOCROverlays() {
        ocrOverlayView.subviews.forEach { $0.removeFromSuperview() }
        let size = imageContainer.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        for (index, block) in ocrBlocks.enumerated() where block.translatedText != block.sourceText {
            let rect = CGRect(
                x: block.normalizedRect.minX * size.width,
                y: block.normalizedRect.minY * size.height,
                width: block.normalizedRect.width * size.width,
                height: block.normalizedRect.height * size.height
            )
            var config = UIButton.Configuration.filled()
            config.baseBackgroundColor = UIColor(
                red: block.backgroundRed,
                green: block.backgroundGreen,
                blue: block.backgroundBlue,
                alpha: 0.92
            )
            config.baseForegroundColor = block.usesLightText ? .white : UIColor(white: 0.08, alpha: 1)
            config.background.cornerRadius = 6
            config.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6)
            config.title = block.translatedText
            config.titleLineBreakMode = .byTruncatingTail
            let fontSize = min(max(rect.height * 0.62, 11), 19)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: fontSize, weight: .semibold)
                return out
            }

            let button = UIButton(configuration: config)
            button.tag = index
            let fitted = button.sizeThatFits(CGSize(width: size.width - 16, height: max(rect.height + 6, 24)))
            let w = max(rect.width, min(fitted.width, size.width - 16))
            let h = max(rect.height + 4, fitted.height)
            let x = min(max(8, rect.midX - w / 2), size.width - w - 8)
            let y = min(max(4, rect.midY - h / 2), size.height - h - 4)
            button.frame = CGRect(x: x, y: y, width: w, height: h)
            button.addTarget(self, action: #selector(ocrBlockTapped(_:)), for: .touchUpInside)
            ocrOverlayView.addSubview(button)
        }
    }

    @objc private func ocrBlockTapped(_ sender: UIButton) {
        guard ocrBlocks.indices.contains(sender.tag) else { return }
        let block = ocrBlocks[sender.tag]
        let alert = UIAlertController(title: block.translatedText, message: block.sourceText, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "复制", style: .default) { [weak self] _ in
            UIPasteboard.general.string = block.translatedText
            self?.appState.showToast("已复制")
        })
        alert.addAction(UIAlertAction(title: "朗读", style: .default) { [weak self] _ in
            guard let self else { return }
            self.appState.speechSynthesizer.toggleSpeak(block.translatedText, language: self.targetLanguage, identifier: "camera.ocr.\(block.id)")
        })
        alert.addAction(UIAlertAction(title: "收藏", style: .default) { [weak self] _ in
            guard let self else { return }
            self.appState.saveCameraFavorite(
                sourceText: block.sourceText,
                translatedText: block.translatedText,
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

    func focusOnDish(_ dish: MenuDishItem?) {
        guard let dish else {
            clearDishHighlight()
            return
        }

        let resolvedBox = MenuDishLocator.locateBox(for: dish, in: ocrBlocks)
        guard let resolvedBox, resolvedBox.isValid else {
            clearDishHighlight()
            return
        }

        focusedDish = dish
        focusedBox = resolvedBox
        ocrOverlayView.isHidden = true
        applyHighlightLayers(for: dish, box: resolvedBox, animatePulse: true)

        let size = imageContainer.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let clampedRect = resolvedBox.rect(in: size).insetBy(dx: -8, dy: -5).intersection(imageContainer.bounds)

        // Moderately zoom in when the dish line is narrow so small menu text reads clearly.
        let desiredZoom: CGFloat = clampedRect.width < size.width * 0.55 ? 1.35 : 1.05
        let clampedZoom = min(scrollView.maximumZoomScale, max(scrollView.minimumZoomScale, desiredZoom))

        let topSafe = view.safeAreaInsets.top + 56
        let visibleTopHeight = max(140, view.bounds.height * 0.46 - topSafe)
        let targetVisibleMidY = topSafe + visibleTopHeight * 0.52

        let scaledCenterX = clampedRect.midX * clampedZoom
        let scaledCenterY = clampedRect.midY * clampedZoom
        let scaledContentW = size.width * clampedZoom
        let scaledContentH = size.height * clampedZoom

        let minOffsetX: CGFloat = 0
        let maxOffsetX = max(0, scaledContentW - scrollView.bounds.width)
        let desiredOffsetX = min(max(minOffsetX, scaledCenterX - scrollView.bounds.width * 0.5), maxOffsetX)

        let minOffsetY = -scrollView.contentInset.top
        let maxOffsetY = max(minOffsetY, scaledContentH + scrollView.contentInset.bottom - scrollView.bounds.height)
        let desiredOffsetY = min(max(minOffsetY, scaledCenterY - targetVisibleMidY), maxOffsetY)

        let applyCameraFocus = {
            self.scrollView.zoomScale = clampedZoom
            self.scrollView.contentOffset = CGPoint(x: desiredOffsetX, y: desiredOffsetY)
        }

        if UIAccessibility.isReduceMotionEnabled {
            applyCameraFocus()
        } else {
            UIView.animate(springDuration: 0.42, bounce: 0.14, animations: applyCameraFocus)
        }
    }

    private func applyHighlightLayers(for dish: MenuDishItem, box: NormalizedBox?, animatePulse: Bool) {
        guard let box, box.isValid else { return }
        let size = imageContainer.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let clampedRect = box.rect(in: size).insetBy(dx: -8, dy: -5).intersection(imageContainer.bounds)

        let fullPath = UIBezierPath(rect: imageContainer.bounds)
        let cutout = UIBezierPath(roundedRect: clampedRect, cornerRadius: 9)
        fullPath.append(cutout)

        spotlightLayer.path = fullPath.cgPath
        spotlightLayer.isHidden = false

        highlightFillLayer.path = cutout.cgPath
        highlightFillLayer.isHidden = false

        highlightBorderLayer.path = cutout.cgPath
        highlightBorderLayer.isHidden = false

        // Floating Chinese name pill anchored cleanly above (or below if near top edge) the highlighted line.
        let title = dish.translatedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            highlightCalloutLabel.text = "  \(title)  "
            let maxPillW = max(80, size.width - 20)
            let fitted = highlightCalloutLabel.sizeThatFits(CGSize(width: maxPillW, height: 26))
            let pillW = min(maxPillW, fitted.width + 8)
            let pillH: CGFloat = 24
            let pillX = min(max(10, clampedRect.midX - pillW / 2), size.width - pillW - 10)
            let aboveY = clampedRect.minY - pillH - 6
            let pillY = aboveY >= 6 ? aboveY : min(size.height - pillH - 6, clampedRect.maxY + 6)
            highlightCalloutLabel.frame = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
            highlightCalloutLabel.isHidden = false
        } else {
            highlightCalloutLabel.isHidden = true
        }

        if animatePulse && !UIAccessibility.isReduceMotionEnabled {
            highlightBorderLayer.removeAnimation(forKey: "tersoPulse")
            let pulse = CAKeyframeAnimation(keyPath: "lineWidth")
            pulse.values = [2.5, 4.2, 2.5]
            pulse.keyTimes = [0, 0.45, 1.0]
            pulse.duration = 0.42
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            highlightBorderLayer.add(pulse, forKey: "tersoPulse")

            highlightCalloutLabel.transform = CGAffineTransform(scaleX: 0.90, y: 0.90)
            highlightCalloutLabel.alpha = 0.4
            UIView.animate(springDuration: 0.34, bounce: 0.22) {
                self.highlightCalloutLabel.transform = .identity
                self.highlightCalloutLabel.alpha = 1
            }
        }
    }

    private func clearDishHighlight() {
        focusedDish = nil
        focusedBox = nil
        spotlightLayer.isHidden = true
        highlightFillLayer.isHidden = true
        highlightBorderLayer.isHidden = true
        highlightCalloutLabel.isHidden = true
        ocrOverlayView.isHidden = false
    }

    @objc private func photoBackgroundTapped() {
        guard focusedDish != nil else { return }
        clearDishHighlight()
        sheetVC?.clearSelectedDish()
    }

    // MARK: - Native 3-Detent Menu Sheet

    private func presentMenuSheet() {
        let sheet = MenuAnalysisSheetViewController(
            appState: appState,
            image: image,
            targetLanguage: targetLanguage,
            initialOCRBlocks: ocrBlocks,
            onFocusDish: { [weak self] dish in
                self?.focusOnDish(dish)
            },
            onOpenSettings: { [weak self] in
                guard let self else { return }
                self.dismiss(animated: true) {
                    self.appState.isSettingsPresented = true
                }
            }
        )
        sheet.isModalInPresentation = true
        if let presenter = sheet.sheetPresentationController {
            let compactID = UISheetPresentationController.Detent.Identifier("compact")
            let compactDetent = UISheetPresentationController.Detent.custom(identifier: compactID) { _ in 116 }
            presenter.detents = [compactDetent, .medium(), .large()]
            presenter.selectedDetentIdentifier = compactID
            presenter.largestUndimmedDetentIdentifier = .medium
            presenter.prefersGrabberVisible = true
            presenter.prefersScrollingExpandsWhenScrolledToEdge = true
        }
        sheetVC = sheet
        present(sheet, animated: true)
    }

    // MARK: - Top Bar Actions

    @objc private func closeTapped() {
        localTranslationBridge.cancel()
        appState.speechSynthesizer.stop()
        dismiss(animated: true)
    }

    @objc private func compareTouchDown() {
        let duration = UIAccessibility.isReduceMotionEnabled ? 0.0 : 0.16
        UIView.animate(withDuration: duration) {
            self.ocrOverlayView.alpha = 0
            self.spotlightLayer.opacity = 0
            self.highlightFillLayer.opacity = 0
            self.highlightBorderLayer.opacity = 0
            self.highlightCalloutLabel.alpha = 0
        }
    }

    @objc private func compareTouchUp() {
        let duration = UIAccessibility.isReduceMotionEnabled ? 0.0 : 0.18
        UIView.animate(withDuration: duration) {
            self.ocrOverlayView.alpha = 1
            self.spotlightLayer.opacity = 1
            self.highlightFillLayer.opacity = 1
            self.highlightBorderLayer.opacity = 1
            self.highlightCalloutLabel.alpha = 1
        }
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

// MARK: - Native UIKit Host for 3-Detent Menu Analysis Sheet

@Observable
@MainActor
private final class MenuSheetModel {
    enum Phase: Equatable {
        case compactReady
        case analyzing
        case result(MenuAnalysisResult)
        case failure(MenuAnalysisFailure)
    }

    var phase: Phase = .compactReady
    var ocrBlocks: [CameraTextBlock] = []
    var ocrStatusNote: String?
    var ocrCount: Int { ocrBlocks.count }
    var selectedDishID: UUID?
    var overrideCurrencyCode: String?
    var thumbnailCache: [UUID: UIImage] = [:]
}

final class MenuAnalysisSheetViewController: UIViewController {
    private let appState: AppState
    private let image: UIImage
    private let targetLanguage: TranslationLanguage
    private let model = MenuSheetModel()
    private let onFocusDish: (MenuDishItem?) -> Void
    private let onOpenSettings: () -> Void
    private var analysisTask: Task<Void, Never>?

    init(
        appState: AppState,
        image: UIImage,
        targetLanguage: TranslationLanguage,
        initialOCRBlocks: [CameraTextBlock],
        onFocusDish: @escaping (MenuDishItem?) -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.appState = appState
        self.image = image
        self.targetLanguage = targetLanguage
        self.model.ocrBlocks = initialOCRBlocks
        self.onFocusDish = onFocusDish
        self.onOpenSettings = onOpenSettings
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let root = MenuAnalysisSheetView(
            appState: appState,
            model: model,
            targetLanguage: targetLanguage,
            onTriggerAnalysis: { [weak self] in self?.startAIAnalysis() },
            onCancelAnalysis: { [weak self] in self?.cancelAnalysis() },
            onReturnToOCR: { [weak self] in self?.returnToCompactOCR() },
            onOpenSettings: onOpenSettings,
            onSelectDish: { [weak self] dish in
                guard let self else { return }
                UISelectionFeedbackGenerator().selectionChanged()
                self.model.selectedDishID = dish.id
                if self.sheetPresentationController?.selectedDetentIdentifier == .large {
                    self.expandToMedium()
                }
                self.onFocusDish(dish)
            }
        )

        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .clear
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
    }

    func updateOCRBlocks(_ blocks: [CameraTextBlock], statusNote: String? = nil) {
        model.ocrBlocks = blocks
        model.ocrStatusNote = statusNote
    }

    func clearSelectedDish() {
        model.selectedDishID = nil
    }

    private func expandToMedium() {
        sheetPresentationController?.animateChanges {
            self.sheetPresentationController?.selectedDetentIdentifier = .medium
        }
    }

    private func collapseToCompact() {
        sheetPresentationController?.animateChanges {
            self.sheetPresentationController?.selectedDetentIdentifier = UISheetPresentationController.Detent.Identifier("compact")
        }
    }

    private func startAIAnalysis() {
        analysisTask?.cancel()
        model.phase = .analyzing
        expandToMedium()

        analysisTask = Task { [weak self] in
            guard let self else { return }
            let credential = await self.appState.resolveActiveAICredential()
            #if DEBUG
            let fixtureOn = self.appState.debugFixtureEnabled
            #else
            let fixtureOn = false
            #endif
            self.appState.refreshAppleIntelligenceAvailability()
            let allowApple = self.appState.appleIntelligenceAvailability.isAvailable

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
                ocrHints = await VisionOCRService.recognizeBlocks(from: self.image, accurate: true, maxBlocks: 40)
            }

            do {
                let result = try await self.appState.menuAnalysisService.analyze(
                    image: self.image,
                    targetLanguage: self.targetLanguage,
                    customPrompt: customMenuPrompt,
                    ocrHints: ocrHints,
                    credential: credential,
                    allowAppleIntelligenceVision: allowApple,
                    debugFixtureEnabled: fixtureOn
                )
                guard !Task.isCancelled else { return }

                var thumbs: [UUID: UIImage] = [:]
                for dish in result.dishes {
                    if let box = dish.dishImageBox, let cropped = box.cropImage(from: self.image) {
                        thumbs[dish.id] = cropped
                    }
                }
                self.model.thumbnailCache = thumbs
                self.model.phase = .result(result)
                if let first = result.dishes.first {
                    self.model.selectedDishID = first.id
                    self.onFocusDish(first)
                }
            } catch let failure as MenuAnalysisFailure {
                guard !Task.isCancelled else { return }
                self.model.phase = .failure(failure)
            } catch {
                guard !Task.isCancelled else { return }
                self.model.phase = .failure(.requestFailed("菜单解析失败"))
            }
        }
    }

    private func cancelAnalysis() {
        analysisTask?.cancel()
        returnToCompactOCR()
    }

    private func returnToCompactOCR() {
        model.phase = .compactReady
        model.selectedDishID = nil
        onFocusDish(nil)
        collapseToCompact()
    }
}

// MARK: - SwiftUI Sheet Body

private struct MenuAnalysisSheetView: View {
    @Bindable var appState: AppState
    @Bindable var model: MenuSheetModel
    let targetLanguage: TranslationLanguage
    let onTriggerAnalysis: () -> Void
    let onCancelAnalysis: () -> Void
    let onReturnToOCR: () -> Void
    let onOpenSettings: () -> Void
    let onSelectDish: (MenuDishItem) -> Void

    private var activeTargetCurrencyCode: String {
        model.overrideCurrencyCode ?? appState.effectiveTargetCurrencyCode(for: targetLanguage)
    }

    var body: some View {
        switch model.phase {
        case .compactReady:
            compactBar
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

    private var compactBar: some View {
        let subtitle: String = {
            if let note = model.ocrStatusNote, !note.isEmpty {
                return model.ocrCount > 0 ? "已识别 \(model.ocrCount) 处 · \(note)" : note
            }
            return model.ocrCount > 0 ? "本机原位译文 · 已识别 \(model.ocrCount) 处" : "本机原位译文"
        }()

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(subtitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
            }
            Spacer()
            Button {
                onTriggerAnalysis()
            } label: {
                Label("AI 解析菜单", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 44)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(TersoTheme.accent)
            .accessibilityIdentifier("terso.cameraAnalyzeMenuButton")
        }
        .padding(.horizontal, 16)
        .padding(.top, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var analyzingView: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在解析菜单…")
                        .font(.headline)
                }
                Spacer()
                Button("取消", action: onCancelAnalysis)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)

            VStack(spacing: 14) {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemFill))
                            .frame(width: 64, height: 64)
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(uiColor: .secondarySystemFill))
                                .frame(width: 150, height: 16)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(uiColor: .tertiarySystemFill))
                                .frame(width: 110, height: 12)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                }
            }
            .redacted(reason: .placeholder)
            Spacer()
        }
    }

    private func failureView(_ failure: MenuAnalysisFailure) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(failure.errorDescription ?? "菜单解析失败")
                .font(.headline)
            HStack(spacing: 12) {
                switch failure {
                case .missingAICredential:
                    Button("去设置", action: onOpenSettings)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .tint(TersoTheme.accent)
                case .visionUnsupported:
                    Button("更换识图模型", action: onOpenSettings)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .tint(TersoTheme.accent)
                case .requestFailed:
                    Button("重试", action: onTriggerAnalysis)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .tint(TersoTheme.accent)
                }
                Button("查看原位译文", action: onReturnToOCR)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func nonMenuFallbackView(_ result: MenuAnalysisResult) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("图文翻译")
                    .font(.title3.bold())
                Spacer()
                let combined = result.fallbackParagraphs.joined(separator: "\n")
                if !combined.isEmpty {
                    Button("复制全部") {
                        UIPasteboard.general.string = combined
                        appState.showToast("已复制")
                    }
                    .font(.subheadline.weight(.medium))
                    Button {
                        appState.speechSynthesizer.toggleSpeak(combined, language: targetLanguage, identifier: "camera.fallback")
                    } label: {
                        Image(systemName: "speaker.wave.2")
                    }
                    .accessibilityLabel("朗读")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if result.fallbackParagraphs.isEmpty {
                        Text("未识别到文字")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(result.fallbackParagraphs.enumerated()), id: \.offset) { _, paragraph in
                            Text(paragraph)
                                .font(.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Divider()
                        }
                    }
                }
                .padding(16)
            }
        }
    }

    private func menuResultView(_ result: MenuAnalysisResult) -> some View {
        let targetCurrency = CurrencyInfo.info(for: activeTargetCurrencyCode)

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("菜单")
                    .font(.title3.bold())
                Text("共 \(result.dishes.count) 道")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button {
                        model.overrideCurrencyCode = nil
                    } label: {
                        HStack {
                            Text("自动匹配目标语言")
                            if model.overrideCurrencyCode == nil { Image(systemName: "checkmark") }
                        }
                    }
                    Divider()
                    ForEach(CurrencyInfo.supported) { info in
                        Button {
                            model.overrideCurrencyCode = info.code
                        } label: {
                            HStack {
                                Text(info.menuTitle)
                                if activeTargetCurrencyCode == info.code && model.overrideCurrencyCode != nil {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(targetCurrency.compactTitle)
                            .font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(TersoTheme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(TersoTheme.accentSoft))
                }
                .accessibilityLabel("切换换算币种")
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 10)

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(result.dishes) { dish in
                        dishRow(dish: dish, resultCurrency: result.detectedCurrencyCode, targetCurrency: targetCurrency)
                        Divider()
                            .padding(.leading, model.thumbnailCache[dish.id] != nil ? 92 : 16)
                    }

                    rateFooter(engineLabel: result.engineLabel)
                        .padding(.top, 14)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 28)
                }
            }
        }
    }

    private func dishRow(dish: MenuDishItem, resultCurrency: String?, targetCurrency: CurrencyInfo) -> some View {
        let thumb = model.thumbnailCache[dish.id]
        let isSelected = model.selectedDishID == dish.id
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
                    .frame(width: 60, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color(uiColor: .separator).opacity(0.45), lineWidth: 0.5)
                    )
            }

            VStack(alignment: .leading, spacing: 4) {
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
                .frame(minWidth: 76, alignment: .trailing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 64)
        .background(isSelected ? TersoTheme.accentSoft.opacity(0.65) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectDish(dish)
        }
    }

    private func rateFooter(engineLabel: String) -> some View {
        let rateText: String = {
            if let rates = appState.exchangeRates {
                return rates.attributionText(isOfflineFallback: appState.isUsingOfflineRates)
            }
            return "暂无法换算汇率"
        }()
        let combined = engineLabel.isEmpty ? rateText : "\(engineLabel) · \(rateText)"
        return HStack {
            Text(combined)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            Spacer()
        }
    }
}
