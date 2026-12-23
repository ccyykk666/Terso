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
    private let highlightBorderLayer = CAShapeLayer()

    private let topBar = UIView()
    private let closeButton = UIButton(type: .system)
    private let compareButton = UIButton(type: .system)
    private let shareButton = UIButton(type: .system)

    private var ocrBlocks: [CameraTextBlock] = []
    private var sheetVC: MenuAnalysisSheetViewController?
    private var didPresentSheet = false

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
        spotlightLayer.fillColor = UIColor.black.withAlphaComponent(0.36).cgColor
        spotlightLayer.isHidden = true
        imageContainer.layer.addSublayer(spotlightLayer)

        highlightBorderLayer.fillColor = UIColor.clear.cgColor
        highlightBorderLayer.strokeColor = TersoTheme.uiAccent.cgColor
        highlightBorderLayer.lineWidth = 2.5
        highlightBorderLayer.isHidden = true
        imageContainer.layer.addSublayer(highlightBorderLayer)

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
        let yOffset = max(0, (bounds.height - height) * 0.25)

        imageContainer.frame = CGRect(x: 0, y: yOffset, width: width, height: height)
        imageView.frame = imageContainer.bounds
        ocrOverlayView.frame = imageContainer.bounds
        scrollView.contentSize = CGSize(width: width, height: max(bounds.height, height + yOffset + 220))
        renderOCROverlays()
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
            let blocks = await VisionOCRService.recognizeBlocks(from: self.image, accurate: true, maxBlocks: 24)
            var resolved = blocks
            if !blocks.isEmpty,
               let translated = await self.appState.translateCameraTexts(
                   blocks.map(\.sourceText),
                   source: self.sourceLanguage,
                   target: self.targetLanguage
               ),
               translated.count == blocks.count {
                for i in blocks.indices {
                    resolved[i].translatedText = translated[i]
                }
            }
            self.ocrBlocks = resolved
            self.renderOCROverlays()
            self.sheetVC?.updateOCRCount(resolved.count)
        }
    }

    private func renderOCROverlays() {
        ocrOverlayView.subviews.forEach { $0.removeFromSuperview() }
        let size = imageContainer.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        for (index, block) in ocrBlocks.enumerated() {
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

    func focusOnDish(box: NormalizedBox?) {
        guard let box, box.isValid else {
            spotlightLayer.isHidden = true
            highlightBorderLayer.isHidden = true
            ocrOverlayView.isHidden = false
            return
        }

        ocrOverlayView.isHidden = true

        let size = imageContainer.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let rect = box.rect(in: size).insetBy(dx: -6, dy: -6)
        let clampedRect = rect.intersection(imageContainer.bounds)

        let fullPath = UIBezierPath(rect: imageContainer.bounds)
        let cutout = UIBezierPath(roundedRect: clampedRect, cornerRadius: 12)
        fullPath.append(cutout)
        spotlightLayer.path = fullPath.cgPath
        spotlightLayer.isHidden = false

        highlightBorderLayer.path = cutout.cgPath
        highlightBorderLayer.isHidden = false

        let visibleTopHeight = view.bounds.height * 0.44
        let targetCenterY = imageContainer.frame.minY + clampedRect.midY * scrollView.zoomScale
        let desiredOffsetY = max(0, targetCenterY - visibleTopHeight * 0.54)
        let maxOffsetY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        let targetPoint = CGPoint(x: scrollView.contentOffset.x, y: min(desiredOffsetY, maxOffsetY))
        if UIAccessibility.isReduceMotionEnabled {
            scrollView.contentOffset = targetPoint
        } else {
            UIView.animate(springDuration: 0.38, bounce: 0.14) {
                self.scrollView.contentOffset = targetPoint
            }
        }
    }

    // MARK: - Native 3-Detent Menu Sheet

    private func presentMenuSheet() {
        let sheet = MenuAnalysisSheetViewController(
            appState: appState,
            image: image,
            targetLanguage: targetLanguage,
            initialOCRCount: ocrBlocks.count,
            onFocusDish: { [weak self] box in
                self?.focusOnDish(box: box)
            },
            onOpenSettings: { [weak self] in
                guard let self else { return }
                self.dismiss(animated: true) {
                    self.appState.isSettingsPresented = true
                }
            },
            onShowStaffCard: { [weak self] dishes, quantities, detectedLangCode, currencyCode, targetCurrencyCode in
                self?.presentStaffCard(
                    dishes: dishes,
                    quantities: quantities,
                    detectedLangCode: detectedLangCode,
                    currencyCode: currencyCode,
                    targetCurrencyCode: targetCurrencyCode
                )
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

    private func presentStaffCard(
        dishes: [MenuDishItem],
        quantities: [UUID: Int],
        detectedLangCode: String?,
        currencyCode: String?,
        targetCurrencyCode: String
    ) {
        let staffVC = StaffOrderCardViewController(
            appState: appState,
            dishes: dishes,
            quantities: quantities,
            originalLanguage: TranslationLanguage.language(forCode: detectedLangCode ?? sourceLanguage.code),
            originalCurrencyCode: currencyCode,
            targetCurrencyCode: targetCurrencyCode
        )
        staffVC.modalPresentationStyle = .fullScreen
        (presentedViewController ?? self).present(staffVC, animated: true)
    }

    // MARK: - Top Bar Actions

    @objc private func closeTapped() {
        appState.speechSynthesizer.stop()
        dismiss(animated: true)
    }

    @objc private func compareTouchDown() {
        let duration = UIAccessibility.isReduceMotionEnabled ? 0.0 : 0.16
        UIView.animate(withDuration: duration) {
            self.ocrOverlayView.alpha = 0
            self.spotlightLayer.opacity = 0
            self.highlightBorderLayer.opacity = 0
        }
    }

    @objc private func compareTouchUp() {
        let duration = UIAccessibility.isReduceMotionEnabled ? 0.0 : 0.18
        UIView.animate(withDuration: duration) {
            self.ocrOverlayView.alpha = 1
            self.spotlightLayer.opacity = 1
            self.highlightBorderLayer.opacity = 1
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
    var ocrCount: Int = 0
    var selectedDishID: UUID?
    var quantities: [UUID: Int] = [:]
    var overrideCurrencyCode: String?
    var thumbnailCache: [UUID: UIImage] = [:]
}

final class MenuAnalysisSheetViewController: UIViewController {
    private let appState: AppState
    private let image: UIImage
    private let targetLanguage: TranslationLanguage
    private let model = MenuSheetModel()
    private let onFocusDish: (NormalizedBox?) -> Void
    private let onOpenSettings: () -> Void
    private let onShowStaffCard: ([MenuDishItem], [UUID: Int], String?, String?, String) -> Void
    private var analysisTask: Task<Void, Never>?

    init(
        appState: AppState,
        image: UIImage,
        targetLanguage: TranslationLanguage,
        initialOCRCount: Int,
        onFocusDish: @escaping (NormalizedBox?) -> Void,
        onOpenSettings: @escaping () -> Void,
        onShowStaffCard: @escaping ([MenuDishItem], [UUID: Int], String?, String?, String) -> Void
    ) {
        self.appState = appState
        self.image = image
        self.targetLanguage = targetLanguage
        self.model.ocrCount = initialOCRCount
        self.onFocusDish = onFocusDish
        self.onOpenSettings = onOpenSettings
        self.onShowStaffCard = onShowStaffCard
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
                self?.model.selectedDishID = dish.id
                self?.onFocusDish(dish.textBox ?? dish.dishImageBox)
            },
            onShowStaffCard: { [weak self] result, targetCurrency in
                guard let self else { return }
                let picked = result.dishes.filter { (self.model.quantities[$0.id] ?? 0) > 0 }
                self.onShowStaffCard(
                    picked,
                    self.model.quantities,
                    result.detectedLanguageCode,
                    result.detectedCurrencyCode ?? picked.compactMap(\.originalCurrency).first,
                    targetCurrency
                )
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

    func updateOCRCount(_ count: Int) {
        model.ocrCount = count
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

            do {
                let result = try await self.appState.menuAnalysisService.analyze(
                    image: self.image,
                    targetLanguage: self.targetLanguage,
                    customPrompt: customMenuPrompt,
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
                    self.onFocusDish(first.textBox ?? first.dishImageBox)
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
    let onShowStaffCard: (MenuAnalysisResult, String) -> Void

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
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.ocrCount > 0 ? "本机原位译文 · 已识别 \(model.ocrCount) 处" : "本机原位译文")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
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
        let selectedDishes = result.dishes.filter { (model.quantities[$0.id] ?? 0) > 0 }
        let totalPortions = selectedDishes.reduce(0) { $0 + (model.quantities[$1.id] ?? 0) }

        return ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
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

                        rateFooter
                            .padding(.top, 14)
                            .padding(.horizontal, 16)
                            .padding(.bottom, totalPortions > 0 ? 96 : 28)
                    }
                }
            }

            if totalPortions > 0 {
                orderSummaryBar(
                    result: result,
                    selectedDishes: selectedDishes,
                    totalPortions: totalPortions,
                    targetCurrency: targetCurrency
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3, bounce: 0.2), value: totalPortions > 0)
    }

    private func dishRow(dish: MenuDishItem, resultCurrency: String?, targetCurrency: CurrencyInfo) -> some View {
        let thumb = model.thumbnailCache[dish.id]
        let isSelected = model.selectedDishID == dish.id
        let qty = model.quantities[dish.id] ?? 0
        let origCurrencyCode = dish.originalCurrency ?? resultCurrency
        let origInfo = origCurrencyCode.map { CurrencyInfo.info(for: $0) }
        let convertedAmount: Double? = {
            guard let price = dish.originalPrice, let orig = origCurrencyCode, let rates = appState.exchangeRates else {
                return nil
            }
            return rates.convert(amount: price, from: orig, to: targetCurrency.code)
        }()

        return HStack(alignment: .top, spacing: 12) {
            if let thumb {
                Image(uiImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 64, height: 64)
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

                Text(dish.originalName)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let summary = dish.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                }

                if !dish.tags.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(dish.tags.prefix(3), id: \.self) { tag in
                            tagChip(tag)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 8) {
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
                }

                quantityControl(for: dish.id, quantity: qty)
            }
            .frame(minWidth: 80, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 78)
        .background(isSelected ? TersoTheme.accentSoft.opacity(0.65) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectDish(dish)
        }
    }

    private func tagChip(_ tag: String) -> some View {
        let isWarning = MenuDishItem.warningTags.contains(tag)
        let isPositive = MenuDishItem.positiveTags.contains(tag)
        let fg: Color = isWarning ? TersoTheme.tagWarningText : (isPositive ? TersoTheme.tagPositiveText : .secondary)
        let bg: Color = isWarning ? TersoTheme.tagWarningFill : (isPositive ? TersoTheme.tagPositiveFill : Color(uiColor: .secondarySystemFill))
        return Text(tag)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(bg))
    }

    @ViewBuilder
    private func quantityControl(for dishID: UUID, quantity: Int) -> some View {
        if quantity == 0 {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                model.quantities[dishID] = 1
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color(uiColor: .secondarySystemFill)))
                    .frame(width: 44, height: 36, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("加入点餐")
        } else {
            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    let next = quantity - 1
                    model.quantities[dishID] = next > 0 ? next : nil
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 24, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("减少一份")

                Text("\(quantity)")
                    .font(.system(size: 14, weight: .bold).monospacedDigit())
                    .frame(minWidth: 16)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    model.quantities[dishID] = quantity + 1
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 24, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("增加一份")
            }
            .foregroundStyle(TersoTheme.accent)
            .padding(.horizontal, 6)
            .frame(height: 28)
            .background(Capsule().fill(TersoTheme.accentSoft))
        }
    }

    private var rateFooter: some View {
        HStack {
            if let rates = appState.exchangeRates {
                Text(rates.attributionText(isOfflineFallback: appState.isUsingOfflineRates))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            } else {
                Text("暂无法换算汇率")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
    }

    private func orderSummaryBar(
        result: MenuAnalysisResult,
        selectedDishes: [MenuDishItem],
        totalPortions: Int,
        targetCurrency: CurrencyInfo
    ) -> some View {
        let origCurrencyCode = result.detectedCurrencyCode ?? selectedDishes.compactMap(\.originalCurrency).first
        let origInfo = origCurrencyCode.map { CurrencyInfo.info(for: $0) }
        var origTotal: Double = 0
        var hasUnpriced = false
        for dish in selectedDishes {
            let count = Double(model.quantities[dish.id] ?? 0)
            if let p = dish.originalPrice {
                origTotal += p * count
            } else {
                hasUnpriced = true
            }
        }
        let convertedTotal: Double? = {
            guard let origCode = origCurrencyCode, origTotal > 0, let rates = appState.exchangeRates else { return nil }
            return rates.convert(amount: origTotal, from: origCode, to: targetCurrency.code)
        }()

        let countText = selectedDishes.count == totalPortions
            ? "已选 \(selectedDishes.count) 道"
            : "\(selectedDishes.count) 道 · \(totalPortions) 份"

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let origInfo, origTotal > 0 {
                        Text("\(countText) · \(origInfo.format(origTotal))")
                            .font(.system(size: 15, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    } else {
                        Text(countText)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                    if hasUnpriced {
                        Text("含未标价项")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if let converted = convertedTotal, origInfo?.code != targetCurrency.code {
                    Text("≈ \(targetCurrency.format(converted))")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(TersoTheme.accent)
                }
            }

            Spacer()

            Button {
                onShowStaffCard(result, targetCurrency.code)
            } label: {
                Text("给店员看")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 42)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(TersoTheme.accent)
            .accessibilityIdentifier("terso.showStaffOrderButton")
        }
        .padding(.horizontal, 16)
        .frame(height: 64)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5)
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}
