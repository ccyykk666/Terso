import SwiftUI
import UIKit

/// Frozen photo translation & on-demand AI menu analysis screen:
/// - Clean vertically-centered photo by default (zero collisions with top/bottom controls)
/// - 100% native iOS 26 Liquid Glass controls (`.glass()` / `.prominentGlass()`)
/// - Dual original comparison: tap top "原图" toggle button OR long-press anywhere on the photo
/// - Crisp anti-overlap in-place OCR translation patches covering the entire menu
/// - Standalone floating "AI 解析菜单" Liquid Glass button; tapping smoothly lifts the photo upward
///   while presenting the native dismissible menu sheet; dismissing slides the photo smoothly back to center
final class CameraFrozenViewController: UIViewController, UIScrollViewDelegate, UIAdaptivePresentationControllerDelegate {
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
    private let analyzeFloatingButton = UIButton(type: .system)

    private var ocrBlocks: [CameraTextBlock] = []
    private var sheetVC: MenuAnalysisSheetViewController?
    private var isSheetPresented = false
    private var isShowingOriginalToggle = false
    private var isLongPressingOriginal = false
    private let localTranslationBridge = LocalTranslationBridge()

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    private var shouldHideOverlaysForOriginal: Bool {
        isShowingOriginalToggle || isLongPressingOriginal
    }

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
        setupFloatingAnalyzeButton()
        runLocalOCRAndTranslation()
        appState.refreshExchangeRatesIfNeeded()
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

        updateCompareButtonAppearance()
        compareButton.accessibilityLabel = "切换原图与译文"
        compareButton.addTarget(self, action: #selector(compareToggleTapped), for: .touchUpInside)
        compareButton.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(compareButton)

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

            compareButton.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            compareButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            compareButton.heightAnchor.constraint(equalToConstant: 40),

            shareButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            shareButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            shareButton.widthAnchor.constraint(equalToConstant: 44),
            shareButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    private func setupFloatingAnalyzeButton() {
        var config = UIButton.Configuration.prominentGlass()
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: "sparkles")
        config.imagePadding = 8
        config.title = "AI 解析菜单"
        config.baseBackgroundColor = TersoTheme.uiAccent
        config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 22, bottom: 12, trailing: 22)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 16, weight: .semibold)
            return out
        }
        analyzeFloatingButton.configuration = config
        analyzeFloatingButton.accessibilityIdentifier = "terso.cameraAnalyzeMenuButton"
        analyzeFloatingButton.addTarget(self, action: #selector(analyzeMenuTapped), for: .touchUpInside)
        analyzeFloatingButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(analyzeFloatingButton)

        NSLayoutConstraint.activate([
            analyzeFloatingButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            analyzeFloatingButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            analyzeFloatingButton.heightAnchor.constraint(equalToConstant: 50),
        ])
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
        config.imagePadding = 6
        config.title = active ? "译文" : "原图"
        if active {
            config.baseBackgroundColor = TersoTheme.uiAccent
        }
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 15, weight: .semibold)
            return out
        }
        compareButton.configuration = config
    }

    private func updateOverlayVisibility(animated: Bool) {
        let targetAlpha: CGFloat = shouldHideOverlaysForOriginal ? 0 : 1
        let targetOpacity: Float = shouldHideOverlaysForOriginal ? 0 : 1
        let apply = {
            self.ocrOverlayView.alpha = targetAlpha
            self.spotlightLayer.opacity = targetOpacity
            self.highlightFillLayer.opacity = targetOpacity
            self.highlightBorderLayer.opacity = targetOpacity
            self.highlightCalloutLabel.alpha = targetAlpha
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.18, animations: apply)
        } else {
            apply()
        }
    }

    // MARK: - Local OCR & Anti-Overlap In-Place Translation

    private func runLocalOCRAndTranslation() {
        Task { [weak self] in
            guard let self else { return }
            let blocks = await VisionOCRService.recognizeBlocks(from: self.image, accurate: true, maxBlocks: 120)
            self.ocrBlocks = blocks
            self.sheetVC?.updateOCRBlocks(blocks)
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
                timeoutPerGroupSeconds: 4.5,
                debugFixtureEnabled: fixtureOn
            )

            var resolved = blocks
            if batchResult.texts.count == blocks.count {
                for i in blocks.indices {
                    resolved[i].translatedText = batchResult.texts[i]
                }
            }
            self.ocrBlocks = resolved
            self.sheetVC?.updateOCRBlocks(resolved)
            self.renderOCROverlays()
        }
    }

    private func renderOCROverlays() {
        ocrOverlayView.subviews.forEach { $0.removeFromSuperview() }
        let size = imageContainer.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        struct CandidatePatch {
            let blockIndex: Int
            let block: CameraTextBlock
            var frame: CGRect
        }

        // 1. Build initial frames locked strictly to each OCR bounding box.
        var patches: [CandidatePatch] = []
        for (index, block) in ocrBlocks.enumerated() {
            let orig = block.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            let trans = block.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trans.isEmpty, trans != orig else { continue }

            let rawRect = CGRect(
                x: block.normalizedRect.minX * size.width,
                y: block.normalizedRect.minY * size.height,
                width: block.normalizedRect.width * size.width,
                height: block.normalizedRect.height * size.height
            )
            guard rawRect.width >= 6, rawRect.height >= 4 else { continue }

            // Allow tiny breathing padding inside the original line without crossing into adjacent columns.
            let padded = rawRect.insetBy(dx: -1.5, dy: -0.5)
            let clamped = CGRect(
                x: max(2, padded.minX),
                y: max(2, padded.minY),
                width: min(padded.width, size.width - max(2, padded.minX) - 2),
                height: min(padded.height, size.height - max(2, padded.minY) - 2)
            )
            patches.append(CandidatePatch(blockIndex: index, block: block, frame: clamped))
        }

        // 2. Anti-overlap pass: sort top-to-bottom and resolve vertical & horizontal collisions strictly.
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

                // If same column (horizontal overlap > 25% of narrower width), clamp vertical bounds cleanly.
                let minW = max(1, min(prev.width, curr.width))
                if xOverlap / minW >= 0.25 {
                    let midY = (prev.maxY + curr.minY) / 2
                    let newPrevMaxY = max(prev.minY + 5, midY - 0.5)
                    let newCurrMinY = min(curr.maxY - 5, midY + 0.5)
                    patches[j].frame = CGRect(x: prev.minX, y: prev.minY, width: prev.width, height: max(5, newPrevMaxY - prev.minY))
                    curr = CGRect(x: curr.minX, y: newCurrMinY, width: curr.width, height: max(5, curr.maxY - newCurrMinY))
                    patches[i].frame = curr
                } else {
                    // Side-by-side collision: trim widths cleanly at midpoint so columns never cross.
                    if prev.minX < curr.minX {
                        let splitX = (prev.maxX + curr.minX) / 2
                        patches[j].frame = CGRect(x: prev.minX, y: prev.minY, width: max(8, splitX - prev.minX - 1), height: prev.height)
                        patches[i].frame = CGRect(x: splitX + 1, y: curr.minY, width: max(8, curr.maxX - splitX - 1), height: curr.height)
                    }
                }
            }
        }

        // 3. Render lightweight tappable labels tightly fitted to each resolved frame.
        for patch in patches {
            let overlay = InPlaceTranslationChip(
                text: patch.block.translatedText,
                backgroundColor: UIColor(
                    red: patch.block.backgroundRed,
                    green: patch.block.backgroundGreen,
                    blue: patch.block.backgroundBlue,
                    alpha: 0.94
                ),
                textColor: patch.block.usesLightText ? .white : UIColor(white: 0.08, alpha: 1),
                frame: patch.frame
            )
            overlay.tag = patch.blockIndex
            overlay.addTarget(self, action: #selector(ocrBlockTapped(_:)), for: .touchUpInside)
            ocrOverlayView.addSubview(overlay)
        }
        updateOverlayVisibility(animated: false)
    }

    @objc private func ocrBlockTapped(_ sender: UIControl) {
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
        updateOverlayVisibility(animated: false)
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

    @objc private func handlePhotoLongPress(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            isLongPressingOriginal = true
            updateOverlayVisibility(animated: true)
        case .ended, .cancelled, .failed:
            isLongPressingOriginal = false
            updateOverlayVisibility(animated: true)
        default:
            break
        }
    }

    // MARK: - On-Demand Native Menu Sheet

    @objc private func analyzeMenuTapped() {
        guard !isSheetPresented else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        isSheetPresented = true

        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0.0 : 0.20) {
            self.analyzeFloatingButton.alpha = 0
            self.analyzeFloatingButton.transform = CGAffineTransform(translationX: 0, y: 18)
        } completion: { _ in
            self.analyzeFloatingButton.isHidden = true
        }

        // Smoothly lift the photo upward to make room for the rising native sheet.
        applyPhotoRestingInsets(animated: true, forceOffset: true)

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
            },
            onCloseSheet: { [weak self] in
                self?.dismissMenuSheet()
            }
        )
        sheet.isModalInPresentation = false
        if let presenter = sheet.sheetPresentationController {
            presenter.detents = [.medium(), .large()]
            presenter.selectedDetentIdentifier = .medium
            presenter.largestUndimmedDetentIdentifier = .medium
            presenter.prefersGrabberVisible = true
            presenter.prefersScrollingExpandsWhenScrolledToEdge = true
            presenter.delegate = self
        }
        sheetVC = sheet
        present(sheet, animated: true)
    }

    private func dismissMenuSheet() {
        guard isSheetPresented else { return }
        if let sheet = sheetVC {
            sheet.dismiss(animated: true) { [weak self] in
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
        clearDishHighlight()

        analyzeFloatingButton.isHidden = false
        analyzeFloatingButton.alpha = 0
        analyzeFloatingButton.transform = CGAffineTransform(translationX: 0, y: 18)
        if UIAccessibility.isReduceMotionEnabled {
            analyzeFloatingButton.alpha = 1
            analyzeFloatingButton.transform = .identity
        } else {
            UIView.animate(springDuration: 0.36, bounce: 0.16) {
                self.analyzeFloatingButton.alpha = 1
                self.analyzeFloatingButton.transform = .identity
            }
        }

        // Smoothly return the photo to vertical center.
        applyPhotoRestingInsets(animated: true, forceOffset: true)
    }

    // MARK: - Top Bar Actions

    @objc private func closeTapped() {
        localTranslationBridge.cancel()
        appState.speechSynthesizer.stop()
        dismiss(animated: true)
    }

    @objc private func compareToggleTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        isShowingOriginalToggle.toggle()
        updateCompareButtonAppearance()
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

    init(text: String, backgroundColor: UIColor, textColor: UIColor, frame: CGRect) {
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
    var ocrBlocks: [CameraTextBlock] = []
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
    private let onCloseSheet: () -> Void
    private var analysisTask: Task<Void, Never>?

    init(
        appState: AppState,
        image: UIImage,
        targetLanguage: TranslationLanguage,
        initialOCRBlocks: [CameraTextBlock],
        onFocusDish: @escaping (MenuDishItem?) -> Void,
        onOpenSettings: @escaping () -> Void,
        onCloseSheet: @escaping () -> Void
    ) {
        self.appState = appState
        self.image = image
        self.targetLanguage = targetLanguage
        self.model.ocrBlocks = initialOCRBlocks
        self.onFocusDish = onFocusDish
        self.onOpenSettings = onOpenSettings
        self.onCloseSheet = onCloseSheet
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
            onRetryAnalysis: { [weak self] in self?.startAIAnalysis() },
            onCloseSheet: { [weak self] in
                self?.analysisTask?.cancel()
                self?.onCloseSheet()
            },
            onOpenSettings: onOpenSettings,
            onSelectDish: { [weak self] dish in
                guard let self else { return }
                UISelectionFeedbackGenerator().selectionChanged()
                self.model.selectedDishID = dish.id
                if self.sheetPresentationController?.selectedDetentIdentifier == .large {
                    self.sheetPresentationController?.animateChanges {
                        self.sheetPresentationController?.selectedDetentIdentifier = .medium
                    }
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

        startAIAnalysis()
    }

    deinit {
        analysisTask?.cancel()
    }

    func updateOCRBlocks(_ blocks: [CameraTextBlock]) {
        model.ocrBlocks = blocks
    }

    func clearSelectedDish() {
        model.selectedDishID = nil
    }

    private func startAIAnalysis() {
        analysisTask?.cancel()
        model.phase = .analyzing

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
                let result = try await self.appState.menuAnalysisService.analyze(
                    image: self.image,
                    targetLanguage: self.targetLanguage,
                    customPrompt: customMenuPrompt,
                    ocrHints: ocrHints,
                    credentials: credentials,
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
}

// MARK: - SwiftUI Sheet Body

private struct MenuAnalysisSheetView: View {
    @Bindable var appState: AppState
    @Bindable var model: MenuSheetModel
    let targetLanguage: TranslationLanguage
    let onRetryAnalysis: () -> Void
    let onCloseSheet: () -> Void
    let onOpenSettings: () -> Void
    let onSelectDish: (MenuDishItem) -> Void

    private var activeTargetCurrencyCode: String {
        model.overrideCurrencyCode ?? appState.effectiveTargetCurrencyCode(for: targetLanguage)
    }

    var body: some View {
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

    private var analyzingView: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在解析菜单…")
                        .font(.headline)
                }
                Spacer()
                Button("取消", action: onCloseSheet)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)

            VStack(spacing: 14) {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemFill))
                            .frame(width: 60, height: 60)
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
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(failure.errorDescription ?? "菜单解析失败")
                    .font(.headline)
                Spacer()
                Button("关闭", action: onCloseSheet)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                switch failure {
                case .missingAICredential:
                    Button("去授权", action: onOpenSettings)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .tint(TersoTheme.accent)
                case .visionUnsupported:
                    Button("更换识图模型", action: onOpenSettings)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .tint(TersoTheme.accent)
                case .requestFailed:
                    Button("重试", action: onRetryAnalysis)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .tint(TersoTheme.accent)
                    Button("模型配置", action: onOpenSettings)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 22)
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
