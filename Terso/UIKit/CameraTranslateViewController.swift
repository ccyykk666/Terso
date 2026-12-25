import AVFoundation
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

/// Pure, unit-testable layout result produced from a VisionKit `RecognizedItem.Bounds` 4-corner quad.
struct LiveScannerOverlayLayout: Equatable, Sendable {
    let center: CGPoint
    let size: CGSize
    let rotationAngle: CGFloat
    let normalizedRect: CGRect
}

/// Pure geometric & language helpers for VisionKit `DataScannerViewController` live AR pills.
enum LiveScannerOverlayGeometry {
    /// Computes pill center, unrotated size, jitter-stabilized rotation angle, and normalized bounding rect
    /// from the 4 corners of a tracked quad in `containerBounds`.
    /// Returns `nil` when `containerBounds` is degenerate, the quad is tiny, or its center falls outside the safe region.
    static func layout(
        topLeft: CGPoint,
        topRight: CGPoint,
        bottomRight: CGPoint,
        bottomLeft: CGPoint,
        in containerBounds: CGRect,
        bottomSafeMargin: CGFloat = 64
    ) -> LiveScannerOverlayLayout? {
        guard containerBounds.width > 1, containerBounds.height > 1 else { return nil }

        let center = CGPoint(
            x: (topLeft.x + topRight.x + bottomRight.x + bottomLeft.x) * 0.25,
            y: (topLeft.y + topRight.y + bottomRight.y + bottomLeft.y) * 0.25
        )
        let usableMaxY = max(containerBounds.minY + 16, containerBounds.maxY - bottomSafeMargin)
        guard center.x >= containerBounds.minX,
              center.x <= containerBounds.maxX,
              center.y >= containerBounds.minY,
              center.y <= usableMaxY
        else {
            return nil
        }

        let topEdgeW = hypot(topRight.x - topLeft.x, topRight.y - topLeft.y)
        let bottomEdgeW = hypot(bottomRight.x - bottomLeft.x, bottomRight.y - bottomLeft.y)
        let leftEdgeH = hypot(bottomLeft.x - topLeft.x, bottomLeft.y - topLeft.y)
        let rightEdgeH = hypot(bottomRight.x - topRight.x, bottomRight.y - topRight.y)

        let rawWidth = max(topEdgeW, bottomEdgeW)
        let rawHeight = max(leftEdgeH, rightEdgeH)
        guard rawWidth >= 6, rawHeight >= 5 else { return nil }

        // Stabilize micro hand-tilt (< 0.03 rad ≈ 1.7°) to crisp horizontal; preserve noticeable slope angles.
        let rawAngle = atan2(topRight.y - topLeft.y, topRight.x - topLeft.x)
        let clampedAngle: CGFloat
        if abs(rawAngle) < 0.03 || abs(rawAngle) > .pi * 0.45 {
            clampedAngle = 0
        } else {
            clampedAngle = rawAngle
        }

        let maxPillW = max(24, containerBounds.width - 12)
        let pillW = min(maxPillW, max(rawWidth * 1.06 + 8, 28))
        let pillH = min(max(rawHeight + 4, 15), 72)

        // Clamp center cleanly inside the safe area so pills never bleed off-screen or over the bottom capsule.
        let halfW = pillW * 0.5
        let halfH = pillH * 0.5
        let clampedCenterX = min(
            max(containerBounds.minX + 6 + halfW, center.x),
            max(containerBounds.minX + 6 + halfW, containerBounds.maxX - 6 - halfW)
        )
        let clampedCenterY = min(
            max(containerBounds.minY + 4 + halfH, center.y),
            max(containerBounds.minY + 4 + halfH, usableMaxY - 4 - halfH)
        )

        // Axis-aligned normalized rect in [0, 1] for 0ms shutter handoff to CameraFrozenViewController.
        let minX = min(topLeft.x, topRight.x, bottomRight.x, bottomLeft.x)
        let maxX = max(topLeft.x, topRight.x, bottomRight.x, bottomLeft.x)
        let minY = min(topLeft.y, topRight.y, bottomRight.y, bottomLeft.y)
        let maxY = max(topLeft.y, topRight.y, bottomRight.y, bottomLeft.y)

        let normMinX = min(max(0, (minX - containerBounds.minX) / containerBounds.width), 1)
        let normMinY = min(max(0, (minY - containerBounds.minY) / containerBounds.height), 1)
        let normMaxX = min(max(normMinX, (maxX - containerBounds.minX) / containerBounds.width), 1)
        let normMaxY = min(max(normMinY, (maxY - containerBounds.minY) / containerBounds.height), 1)

        return LiveScannerOverlayLayout(
            center: CGPoint(x: clampedCenterX, y: clampedCenterY),
            size: CGSize(width: pillW, height: pillH),
            rotationAngle: clampedAngle,
            normalizedRect: CGRect(
                x: normMinX,
                y: normMinY,
                width: normMaxX - normMinX,
                height: normMaxY - normMinY
            )
        )
    }

    /// Resolves a concrete `TranslationLanguage` to the closest identifier in
    /// `DataScannerViewController.supportedTextRecognitionLanguages`.
    /// Returns `[]` for `.autoDetect` or unsupported codes so VisionKit auto-detects cleanly.
    static func resolveScannerLanguages(
        for source: TranslationLanguage,
        supported: [String]
    ) -> [String] {
        guard !source.isAutoDetect, !supported.isEmpty else { return [] }
        let normalizedCode = source.code.replacingOccurrences(of: "_", with: "-").lowercased()

        if let exact = supported.first(where: {
            $0.replacingOccurrences(of: "_", with: "-").lowercased() == normalizedCode
        }) {
            return [exact]
        }

        if let scriptPrefix = supported.first(where: {
            $0.replacingOccurrences(of: "_", with: "-").lowercased().hasPrefix(normalizedCode + "-")
        }) {
            return [scriptPrefix]
        }

        let primary = normalizedCode.split(separator: "-").first.map(String.init) ?? normalizedCode
        if primary == "zh" {
            if normalizedCode.contains("hant"),
               let hant = supported.first(where: {
                   let lower = $0.replacingOccurrences(of: "_", with: "-").lowercased()
                   return lower.contains("hant") || lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk")
               }) {
                return [hant]
            }
            if normalizedCode.contains("hans"),
               let hans = supported.first(where: {
                   let lower = $0.replacingOccurrences(of: "_", with: "-").lowercased()
                   return lower.contains("hans") || lower.hasPrefix("zh-cn")
               }) {
                return [hans]
            }
        }

        if let primaryMatch = supported.first(where: {
            let candidatePrimary = $0
                .replacingOccurrences(of: "_", with: "-")
                .lowercased()
                .split(separator: "-")
                .first
                .map(String.init)
            return candidatePrimary == primary
        }) {
            return [primaryMatch]
        }

        return []
    }
}

/// Native live camera translation screen powered by Apple VisionKit `DataScannerViewController`:
/// - 60fps hardware optical-flow text tracking identical to iOS Camera Live Text
/// - Native 4:3 portrait viewfinder, bottom Liquid Glass language capsule, synced zoom, Torch | Shutter | Album bar
/// - Strictly on-device Apple `Translation` framework incremental per-UUID translation with zero redundant re-translation
/// - 0ms live translated block handoff into `CameraFrozenViewController` on shutter capture
final class CameraTranslateViewController: UIViewController {
    private struct TrackedTextItem {
        var transcript: String
        var bounds: RecognizedItem.Bounds
    }

    private let appState: AppState
    private let observer = StateObserver()
    private let torchQueue = DispatchQueue(label: "terso.camera.torch")

    // MARK: - VisionKit DataScanner Engine
    private var dataScanner: DataScannerViewController?
    private var activeScannerSourceLanguage: TranslationLanguage?
    private var lastObservedSourceLanguage: TranslationLanguage?
    private var lastObservedTargetLanguage: TranslationLanguage?
    private var isViewVisible = false
    private var isCapturingPhoto = false

    // MARK: - 60fps Tracked Items & Incremental Local Translation
    private let localTranslationBridge = LocalTranslationBridge()
    private let liveDetectedLanguageTracker = LiveDetectedLanguageTracker()
    private var trackedTexts: [UUID: TrackedTextItem] = [:]
    private var activeARPills: [UUID: UILabel] = [:]
    private var translationCache: [String: String] = [:]
    private var inFlightTranscripts: Set<String> = []
    private var liveTranslationTasks: [UUID: Task<Void, Never>] = [:]
    private var translationGeneration: Int = 0

    // MARK: - Camera Controls State
    private var isFlashOn = false
    private var liveMissingLanguage: Locale.Language?
    private var isDownloadingLanguagePack = false
    private var permissionUnavailableView: UIContentUnavailableView?

    // MARK: - Views
    private let viewfinderContainer = UIView()
    private let scannerHostContainer = UIView()
    weak var controls: CameraControls?

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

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
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        localTranslationBridge.attach(to: self)
        setupViews()
        bindState()
        let initialTarget = appState.cameraTargetLanguage
        Task.detached(priority: .utility) {
            VisionOCRService.warmupIfNeeded()
            await LocalTranslationRuntimeCache.shared.warmupCommonLanguages(target: initialTarget)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isViewVisible = true
        checkPermissionAndStartScanner()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isViewVisible = false
        cancelLiveTranslationTasks()
        localTranslationBridge.cancel()
        stopScanner()
        turnOffTorchIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateScannerRegionOfInterest()
    }

    // MARK: - Layout Setup (Native 4:3 Viewfinder + Bottom Language Pill)

    private func setupViews() {
        viewfinderContainer.backgroundColor = .black
        viewfinderContainer.clipsToBounds = true
        viewfinderContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(viewfinderContainer)

        // Hosts DataScannerViewController.view below the floating Liquid Glass controls.
        scannerHostContainer.backgroundColor = .black
        scannerHostContainer.clipsToBounds = true
        scannerHostContainer.translatesAutoresizingMaskIntoConstraints = false
        viewfinderContainer.addSubview(scannerHostContainer)

        let stageGuide = UILayoutGuide()
        view.addLayoutGuide(stageGuide)

        let aspect43 = viewfinderContainer.heightAnchor.constraint(
            equalTo: viewfinderContainer.widthAnchor,
            multiplier: 4.0 / 3.0
        )
        aspect43.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            stageGuide.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stageGuide.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stageGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stageGuide.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            viewfinderContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            viewfinderContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            viewfinderContainer.centerYAnchor.constraint(equalTo: stageGuide.centerYAnchor),
            viewfinderContainer.topAnchor.constraint(greaterThanOrEqualTo: stageGuide.topAnchor),
            viewfinderContainer.bottomAnchor.constraint(lessThanOrEqualTo: stageGuide.bottomAnchor),
            aspect43,

            scannerHostContainer.topAnchor.constraint(equalTo: viewfinderContainer.topAnchor),
            scannerHostContainer.bottomAnchor.constraint(equalTo: viewfinderContainer.bottomAnchor),
            scannerHostContainer.leadingAnchor.constraint(equalTo: viewfinderContainer.leadingAnchor),
            scannerHostContainer.trailingAnchor.constraint(equalTo: viewfinderContainer.trailingAnchor),

        ])
    }

    private func bindState() {
        observer.start { [weak self] in
            self?.syncLanguageButtons()
        }
    }

    private func syncLanguageButtons() {
        let src = appState.cameraSourceLanguage
        let dst = appState.cameraTargetLanguage
        let sourceChanged = (lastObservedSourceLanguage != nil && lastObservedSourceLanguage != src)
        let targetChanged = (lastObservedTargetLanguage != nil && lastObservedTargetLanguage != dst)
        lastObservedSourceLanguage = src
        lastObservedTargetLanguage = dst

        if sourceChanged {
            handleSourceLanguageChanged()
        } else if targetChanged {
            handleTargetLanguageChanged()
        }
    }

    private func handleSourceLanguageChanged() {
        liveDetectedLanguageTracker.clear()
        liveMissingLanguage = nil
        controls?.downloadTitle = nil
        cancelLiveTranslationTasks()
        translationCache.removeAll()
        clearAROverlays(clearTracked: true)

        guard isViewVisible,
              DataScannerViewController.isSupported,
              AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        else { return }
        rebuildDataScannerAndStart()
    }

    private func handleTargetLanguageChanged() {
        liveMissingLanguage = nil
        controls?.downloadTitle = nil
        cancelLiveTranslationTasks()
        translationCache.removeAll()
        clearAROverlays(clearTracked: false)

        // Keep DataScanner running seamlessly and immediately re-translate all tracked items into the new target.
        let ids = Array(trackedTexts.keys)
        if !ids.isEmpty {
            scheduleIncrementalTranslation(for: ids)
        }
    }

    // MARK: - VisionKit DataScanner Permissions & Lifecycle

    private func checkPermissionAndStartScanner() {
        guard DataScannerViewController.isSupported else {
            showUnavailableState(
                title: "当前设备不支持实时扫描",
                buttonTitle: "从相册选择",
                action: { [weak self] in self?.albumTapped() }
            )
            return
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            hideUnavailableState()
            installOrResumeDataScanner()
        case .notDetermined:
            Task { @MainActor [weak self] in
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                guard let self else { return }
                if granted {
                    self.hideUnavailableState()
                    if self.isViewVisible {
                        self.installOrResumeDataScanner()
                    }
                } else {
                    self.showUnavailableState(
                        title: "需要相机权限",
                        buttonTitle: "系统设置",
                        action: { [weak self] in self?.appState.openSystemSettings() }
                    )
                }
            }
        case .denied, .restricted:
            showUnavailableState(
                title: "需要相机权限",
                buttonTitle: "系统设置",
                action: { [weak self] in self?.appState.openSystemSettings() }
            )
        @unknown default:
            break
        }
    }

    private func installOrResumeDataScanner() {
        let desiredSource = appState.cameraSourceLanguage
        if dataScanner == nil || activeScannerSourceLanguage != desiredSource {
            rebuildDataScannerAndStart()
            return
        }
        startScannerIfNeeded()
    }

    private func rebuildDataScannerAndStart() {
        tearDownDataScanner()

        let source = appState.cameraSourceLanguage
        let languages = LiveScannerOverlayGeometry.resolveScannerLanguages(
            for: source,
            supported: DataScannerViewController.supportedTextRecognitionLanguages
        )
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.text(languages: languages)],
            qualityLevel: .balanced,
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: true,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: false,
            isHighlightingEnabled: false
        )
        scanner.delegate = self
        scanner.overrideUserInterfaceStyle = .dark

        addChild(scanner)
        scanner.view.translatesAutoresizingMaskIntoConstraints = false
        scannerHostContainer.addSubview(scanner.view)
        NSLayoutConstraint.activate([
            scanner.view.topAnchor.constraint(equalTo: scannerHostContainer.topAnchor),
            scanner.view.bottomAnchor.constraint(equalTo: scannerHostContainer.bottomAnchor),
            scanner.view.leadingAnchor.constraint(equalTo: scannerHostContainer.leadingAnchor),
            scanner.view.trailingAnchor.constraint(equalTo: scannerHostContainer.trailingAnchor),
        ])
        scanner.didMove(toParent: self)

        dataScanner = scanner
        activeScannerSourceLanguage = source
        updateZoomButtonTitle(for: 1.0)
        view.layoutIfNeeded()
        updateScannerRegionOfInterest()
        startScannerIfNeeded()
    }

    private func tearDownDataScanner() {
        clearAROverlays(clearTracked: true)
        guard let existing = dataScanner else { return }
        if existing.isScanning {
            existing.stopScanning()
        }
        existing.delegate = nil
        existing.willMove(toParent: nil)
        existing.view.removeFromSuperview()
        existing.removeFromParent()
        dataScanner = nil
        activeScannerSourceLanguage = nil
    }

    private func startScannerIfNeeded() {
        guard let scanner = dataScanner, isViewVisible, !isDownloadingLanguagePack else { return }
        guard !scanner.isScanning else { return }
        do {
            try scanner.startScanning()
        } catch {
            showUnavailableState(
                title: "实时扫描启动失败",
                buttonTitle: "从相册选择",
                action: { [weak self] in self?.albumTapped() }
            )
        }
    }

    private func stopScanner() {
        guard let scanner = dataScanner, scanner.isScanning else { return }
        scanner.stopScanning()
    }

    private func updateScannerRegionOfInterest() {
        guard let scanner = dataScanner else { return }
        let b = scanner.view.bounds
        guard b.width > 10, b.height > 80 else { return }
        let roi = CGRect(x: 0, y: 0, width: b.width, height: b.height - 64)
        if scanner.regionOfInterest != roi {
            scanner.regionOfInterest = roi
        }
    }

    private func showUnavailableState(title: String, buttonTitle: String, action: @escaping () -> Void) {
        if let existing = permissionUnavailableView {
            existing.removeFromSuperview()
            permissionUnavailableView = nil
        }
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: "camera.fill")
        config.imageProperties.tintColor = .secondaryLabel
        config.text = title
        config.textProperties.color = .white
        var btn = UIButton.Configuration.prominentGlass()
        btn.title = buttonTitle
        btn.baseBackgroundColor = TersoTheme.uiAccent
        config.button = btn
        config.buttonProperties.primaryAction = UIAction { _ in action() }
        let unavailable = UIContentUnavailableView(configuration: config)
        unavailable.translatesAutoresizingMaskIntoConstraints = false
        viewfinderContainer.addSubview(unavailable)
        NSLayoutConstraint.activate([
            unavailable.centerXAnchor.constraint(equalTo: viewfinderContainer.centerXAnchor),
            unavailable.centerYAnchor.constraint(equalTo: viewfinderContainer.centerYAnchor, constant: -12),
            unavailable.leadingAnchor.constraint(greaterThanOrEqualTo: viewfinderContainer.leadingAnchor, constant: 24),
            unavailable.trailingAnchor.constraint(lessThanOrEqualTo: viewfinderContainer.trailingAnchor, constant: -24),
        ])
        permissionUnavailableView = unavailable

        controls?.available = false
    }

    private func hideUnavailableState() {
        permissionUnavailableView?.removeFromSuperview()
        permissionUnavailableView = nil
        controls?.available = true
    }

    private func updateFlashButtonAppearance() {
        controls?.torch = isFlashOn
    }

    func flashTapped() {
        let nextState = !isFlashOn
        isFlashOn = nextState
        updateFlashButtonAppearance()

        torchQueue.async { [weak self] in
            var applied = false
            if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
               device.hasTorch,
               device.isTorchAvailable {
                let desiredMode: AVCaptureDevice.TorchMode = nextState ? .on : .off
                if device.isTorchModeSupported(desiredMode) {
                    do {
                        try device.lockForConfiguration()
                        device.torchMode = desiredMode
                        device.unlockForConfiguration()
                        applied = true
                    } catch {
                        applied = false
                    }
                }
            }
            if !applied {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isFlashOn = false
                    self.updateFlashButtonAppearance()
                    self.appState.showToast("当前模式暂不支持手电筒")
                }
            }
        }
    }

    private func turnOffTorchIfNeeded() {
        guard isFlashOn else { return }
        isFlashOn = false
        updateFlashButtonAppearance()
        torchQueue.async {
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  device.hasTorch,
                  device.isTorchModeSupported(.off)
            else { return }
            do {
                try device.lockForConfiguration()
                device.torchMode = .off
                device.unlockForConfiguration()
            } catch {
                // Ignore best-effort cleanup
            }
        }
    }

    func zoomToggleTapped() {
        guard let scanner = dataScanner else { return }
        let target: Double = scanner.zoomFactor < 1.5 ? 2.0 : 1.0
        let clamped = min(max(target, scanner.minZoomFactor), scanner.maxZoomFactor)
        scanner.zoomFactor = clamped
        updateZoomButtonTitle(for: clamped)
    }

    private func updateZoomButtonTitle(for factor: Double) {
        let label = factor < 1.05
            ? "1×"
            : String(format: "%.1f×", factor).replacingOccurrences(of: ".0×", with: "×")
        controls?.zoom = label
    }

    func shutterTapped() {
        guard !isCapturingPhoto, let scanner = dataScanner else { return }
        TersoHaptics.medium()
        isCapturingPhoto = true
        controls?.capturing = true

        let containerBounds = scanner.view.bounds
        let liveSnapshotBlocks = makeInitialLiveBlocksSnapshot(in: containerBounds)
        let srcLang = appState.cameraSourceLanguage
        let hintedLang = srcLang.isAutoDetect ? liveDetectedLanguageTracker.validLanguage() : nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isCapturingPhoto = false
                self.controls?.capturing = false
            }
            do {
                let capturedImage = try await scanner.capturePhoto()
                // Prepare display & OCR downsampled images on a high-priority background thread and head-start OCR.
                let (displayImage, ocrTask) = await Task.detached(priority: .userInteractive) {
                    let display = capturedImage.tersoNormalizedUpright(maxDimension: 1440)
                    let ocrImage = capturedImage.tersoNormalizedUpright(maxDimension: 1024)
                    let headStart = Task.detached(priority: .userInteractive) {
                        await VisionOCRService.recognizeBlocks(
                            from: ocrImage,
                            accurate: true,
                            sourceLanguage: srcLang,
                            hintedSourceLanguage: hintedLang,
                            maxBlocks: 120
                        )
                    }
                    return (display, headStart)
                }.value

                guard !Task.isCancelled else { return }
                self.presentFrozenPhoto(
                    displayImage,
                    prefetchedOCRTask: ocrTask,
                    hintedSourceLanguage: hintedLang,
                    initialLiveBlocks: liveSnapshotBlocks
                )
            } catch {
                self.appState.showToast("拍照失败，请重试")
            }
        }
    }

    func liveDownloadPackTapped() {
        guard !isDownloadingLanguagePack else { return }
        guard let lang = liveMissingLanguage else {
            appState.openSystemSettings()
            return
        }
        isDownloadingLanguagePack = true
        controls?.downloading = true
        localTranslationBridge.triggerLanguagePackDownload(
            source: lang,
            target: appState.cameraTargetLanguage,
            from: self
        ) { [weak self] outcome in
            guard let self else { return }
            self.isDownloadingLanguagePack = false
            self.controls?.downloading = false
            switch outcome {
            case .installed:
                self.liveMissingLanguage = nil
                self.controls?.downloadTitle = nil
                self.translationCache.removeAll()
                self.clearAROverlays(clearTracked: false)
                self.appState.showToast("离线语言包已就绪")
                let ids = Array(self.trackedTexts.keys)
                if !ids.isEmpty {
                    self.scheduleIncrementalTranslation(for: ids)
                }
            case .unsupported:
                self.controls?.downloadTitle = nil
                self.appState.showToast("苹果系统暂不支持该语种离线包，拍照后可点「AI 翻译」")
            case .failedOrDismissed:
                self.appState.showToast("可在系统设置 → 翻译 → 已下载的语言中下载")
                self.appState.openSystemSettings()
            }
        }
    }

    func albumTapped() {
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func presentFrozenPhoto(
        _ image: UIImage,
        prefetchedOCRTask: Task<[CameraTextBlock], Never>? = nil,
        hintedSourceLanguage: Locale.Language? = nil,
        initialLiveBlocks: [CameraTextBlock] = []
    ) {
        let normalized: UIImage
        if image.imageOrientation == .up && max(image.size.width, image.size.height) <= 1440 {
            normalized = image
        } else {
            normalized = image.tersoNormalizedUpright(maxDimension: 1440)
        }
        let frozenVC = CameraFrozenViewController(
            appState: appState,
            image: normalized,
            sourceLanguage: appState.cameraSourceLanguage,
            targetLanguage: appState.cameraTargetLanguage,
            initialTranslationCache: translationCache,
            prefetchedOCRTask: prefetchedOCRTask,
            hintedSourceLanguage: hintedSourceLanguage,
            initialLiveBlocks: initialLiveBlocks
        )
        frozenVC.modalPresentationStyle = .fullScreen
        frozenVC.modalTransitionStyle = .crossDissolve
        present(frozenVC, animated: true)
    }

    // MARK: - 60fps Overlay Rendering & Incremental On-Device Translation

    private func cancelLiveTranslationTasks() {
        translationGeneration &+= 1
        liveTranslationTasks.values.forEach { $0.cancel() }
        liveTranslationTasks.removeAll()
        inFlightTranscripts.removeAll()
    }

    private func clearAROverlays(clearTracked: Bool) {
        if clearTracked {
            trackedTexts.removeAll()
        }
        activeARPills.values.forEach { $0.removeFromSuperview() }
        activeARPills.removeAll()
    }

    private func cachedTranslation(for transcript: String) -> String? {
        let src = appState.cameraSourceLanguage
        let dst = appState.cameraTargetLanguage
        if let local = translationCache[transcript],
           !local.isEmpty,
           local.caseInsensitiveCompare(transcript) != .orderedSame {
            return local
        }
        if let persistent = LocalTranslationMemoryCache.shared.lookup(text: transcript, source: src, target: dst),
           !persistent.isEmpty,
           persistent.caseInsensitiveCompare(transcript) != .orderedSame {
            translationCache[transcript] = persistent
            return persistent
        }
        return nil
    }

    private func upsertARPill(for id: UUID, translatedText: String, bounds: RecognizedItem.Bounds, animateAppear: Bool) {
        guard let scanner = dataScanner else { return }
        let overlayContainer = scanner.overlayContainerView
        guard let layout = LiveScannerOverlayGeometry.layout(
            topLeft: bounds.topLeft,
            topRight: bounds.topRight,
            bottomRight: bounds.bottomRight,
            bottomLeft: bounds.bottomLeft,
            in: overlayContainer.bounds,
            bottomSafeMargin: 64
        ) else {
            if let existing = activeARPills.removeValue(forKey: id) {
                existing.removeFromSuperview()
            }
            return
        }

        let targetFontSize = min(max(layout.size.height * 0.66, 9.5), 18)

        if let existing = activeARPills[id] {
            if existing.text != translatedText {
                existing.text = translatedText
            }
            if abs(existing.font.pointSize - targetFontSize) > 0.75 {
                existing.font = .systemFont(ofSize: targetFontSize, weight: .semibold)
            }
            // Always update bounds + center + transform (never frame on a rotated UIView).
            existing.bounds = CGRect(origin: .zero, size: layout.size)
            existing.center = layout.center
            existing.transform = CGAffineTransform(rotationAngle: layout.rotationAngle)
            existing.layer.cornerRadius = min(6, layout.size.height * 0.25)
        } else {
            let pill = UILabel()
            pill.text = translatedText
            pill.font = .systemFont(ofSize: targetFontSize, weight: .semibold)
            pill.textColor = .white
            pill.backgroundColor = UIColor(white: 0.08, alpha: 0.86)
            pill.layer.cornerRadius = min(6, layout.size.height * 0.25)
            pill.layer.cornerCurve = .continuous
            pill.clipsToBounds = true
            pill.textAlignment = .center
            pill.numberOfLines = 1
            pill.adjustsFontSizeToFitWidth = true
            pill.minimumScaleFactor = 0.55
            pill.isUserInteractionEnabled = false
            pill.bounds = CGRect(origin: .zero, size: layout.size)
            pill.center = layout.center
            pill.transform = CGAffineTransform(rotationAngle: layout.rotationAngle)
            overlayContainer.addSubview(pill)
            activeARPills[id] = pill

            if animateAppear && !UIAccessibility.isReduceMotionEnabled {
                pill.alpha = 0
                UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                    pill.alpha = 1
                }
            }
        }
    }

    private func scheduleIncrementalTranslation(for ids: [UUID]) {
        guard !isDownloadingLanguagePack, presentedViewController == nil else { return }

        var uncachedUnique: [String] = []
        var seenInBatch = Set<String>()

        for id in ids {
            guard let item = trackedTexts[id] else { continue }
            let transcript = item.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !transcript.isEmpty else { continue }

            // 0ms immediate paint on cache hit.
            if let cached = cachedTranslation(for: transcript) {
                upsertARPill(for: id, translatedText: cached, bounds: item.bounds, animateAppear: true)
                continue
            }

            guard LocalTranslationBridge.isTranslatableOverlayText(transcript),
                  !inFlightTranscripts.contains(transcript),
                  seenInBatch.insert(transcript).inserted
            else { continue }

            uncachedUnique.append(transcript)
        }

        guard !uncachedUnique.isEmpty else { return }

        for text in uncachedUnique {
            inFlightTranscripts.insert(text)
        }

        let taskID = UUID()
        let generation = translationGeneration
        let src = appState.cameraSourceLanguage
        let dst = appState.cameraTargetLanguage
        #if DEBUG
        let fixtureOn = appState.debugFixtureEnabled
        #else
        let fixtureOn = false
        #endif

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.liveTranslationTasks.removeValue(forKey: taskID)
                if self.translationGeneration == generation {
                    for text in uncachedUnique {
                        self.inFlightTranscripts.remove(text)
                    }
                }
            }

            let batch = await self.localTranslationBridge.translate(
                texts: uncachedUnique,
                source: src,
                target: dst,
                timeoutPerGroupSeconds: 1.8,
                debugFixtureEnabled: fixtureOn,
                onPartialUpdate: { [weak self] partialTexts in
                    guard let self,
                          !Task.isCancelled,
                          self.translationGeneration == generation,
                          self.presentedViewController == nil
                    else { return }
                    self.applyLiveTranslations(originals: uncachedUnique, translations: partialTexts)
                }
            )
            guard !Task.isCancelled, self.translationGeneration == generation else { return }

            if let dominant = batch.dominantDetectedLanguage {
                self.liveDetectedLanguageTracker.record(dominant)
            }
            self.liveMissingLanguage = batch.missingSourceLanguage
            if let missingLang = batch.missingSourceLanguage, batch.missingLanguagePack {
                let langName = LocalTranslationBridge.localizedLanguageName(for: missingLang)
                self.controls?.downloadTitle = "下载\(langName)离线包"
            } else if batch.translatedCount > 0 {
                self.controls?.downloadTitle = nil
            }

            if batch.texts.count == uncachedUnique.count {
                self.applyLiveTranslations(originals: uncachedUnique, translations: batch.texts)
            }
        }
        liveTranslationTasks[taskID] = task
    }

    private func applyLiveTranslations(originals: [String], translations: [String]) {
        var updatedSet = Set<String>()
        for (offset, original) in originals.enumerated() where translations.indices.contains(offset) {
            let translated = translations[offset].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !translated.isEmpty, translated.caseInsensitiveCompare(original) != .orderedSame else { continue }
            if translationCache[original] != translated {
                translationCache[original] = translated
                updatedSet.insert(original)
            }
        }
        guard !updatedSet.isEmpty else { return }

        for (id, item) in trackedTexts {
            let trimmed = item.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if updatedSet.contains(trimmed), let translated = translationCache[trimmed] {
                upsertARPill(for: id, translatedText: translated, bounds: item.bounds, animateAppear: true)
            }
        }
    }

    /// Snapshots all currently translated tracked items into normalized `CameraTextBlock`s for 0ms
    /// frozen-photo continuity immediately after shutter tap.
    private func makeInitialLiveBlocksSnapshot(in containerBounds: CGRect) -> [CameraTextBlock] {
        guard containerBounds.width > 1, containerBounds.height > 1 else { return [] }
        var blocks: [CameraTextBlock] = []
        blocks.reserveCapacity(trackedTexts.count)
        for (id, item) in trackedTexts {
            let trimmed = item.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let translated = cachedTranslation(for: trimmed),
                  let layout = LiveScannerOverlayGeometry.layout(
                      topLeft: item.bounds.topLeft,
                      topRight: item.bounds.topRight,
                      bottomRight: item.bounds.bottomRight,
                      bottomLeft: item.bounds.bottomLeft,
                      in: containerBounds,
                      bottomSafeMargin: 0
                  )
            else { continue }

            blocks.append(
                CameraTextBlock(
                    id: id.uuidString,
                    sourceText: trimmed,
                    translatedText: translated,
                    normalizedRect: layout.normalizedRect,
                    backgroundRed: 0.10,
                    backgroundGreen: 0.10,
                    backgroundBlue: 0.12,
                    usesLightText: true
                )
            )
        }
        return blocks
    }
}

// MARK: - VisionKit DataScannerViewControllerDelegate (60fps Hardware Tracking)

extension CameraTranslateViewController: DataScannerViewControllerDelegate {
    func dataScanner(
        _ dataScanner: DataScannerViewController,
        didAdd addedItems: [RecognizedItem],
        allItems: [RecognizedItem]
    ) {
        var addedIDs: [UUID] = []
        addedIDs.reserveCapacity(addedItems.count)

        for item in addedItems {
            guard case .text(let text) = item else { continue }
            let transcript = text.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !transcript.isEmpty else { continue }
            trackedTexts[text.id] = TrackedTextItem(transcript: transcript, bounds: text.bounds)
            addedIDs.append(text.id)
        }

        if !addedIDs.isEmpty {
            scheduleIncrementalTranslation(for: addedIDs)
        }
    }

    func dataScanner(
        _ dataScanner: DataScannerViewController,
        didUpdate updatedItems: [RecognizedItem],
        allItems: [RecognizedItem]
    ) {
        var changedTranscriptIDs: [UUID] = []

        for item in updatedItems {
            guard case .text(let text) = item else { continue }
            let transcript = text.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !transcript.isEmpty else { continue }

            let previousTranscript = trackedTexts[text.id]?.transcript
            trackedTexts[text.id] = TrackedTextItem(transcript: transcript, bounds: text.bounds)

            // 60fps geometry-only update: zero re-translation when text is unchanged.
            if let cached = cachedTranslation(for: transcript) {
                upsertARPill(for: text.id, translatedText: cached, bounds: text.bounds, animateAppear: false)
            } else if previousTranscript != transcript {
                changedTranscriptIDs.append(text.id)
            }
        }

        if !changedTranscriptIDs.isEmpty {
            scheduleIncrementalTranslation(for: changedTranscriptIDs)
        }
    }

    func dataScanner(
        _ dataScanner: DataScannerViewController,
        didRemove removedItems: [RecognizedItem],
        allItems: [RecognizedItem]
    ) {
        for item in removedItems {
            trackedTexts.removeValue(forKey: item.id)
            if let pill = activeARPills.removeValue(forKey: item.id) {
                if UIAccessibility.isReduceMotionEnabled {
                    pill.removeFromSuperview()
                } else {
                    UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseIn, .allowUserInteraction]) {
                        pill.alpha = 0
                    } completion: { _ in
                        pill.removeFromSuperview()
                    }
                }
            }
        }
    }

    func dataScannerDidZoom(_ dataScanner: DataScannerViewController) {
        updateZoomButtonTitle(for: dataScanner.zoomFactor)
    }

    func dataScanner(
        _ dataScanner: DataScannerViewController,
        becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
    ) {
        clearAROverlays(clearTracked: true)
        guard isViewVisible else { return }
        switch error {
        case .cameraRestricted:
            showUnavailableState(
                title: "需要相机权限",
                buttonTitle: "系统设置",
                action: { [weak self] in self?.appState.openSystemSettings() }
            )
        case .unsupported:
            showUnavailableState(
                title: "当前设备不支持实时扫描",
                buttonTitle: "从相册选择",
                action: { [weak self] in self?.albumTapped() }
            )
        @unknown default:
            break
        }
    }
}

/// Thread-safe tracker storing the dominant scene language detected in live camera frames (valid for 2.5s)
/// so shutter captures skip blind 18-language Vision auto-detection.
private final class LiveDetectedLanguageTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var language: Locale.Language?
    private var timestamp: CFAbsoluteTime = 0

    func record(_ newLanguage: Locale.Language, now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        lock.lock()
        language = newLanguage
        timestamp = now
        lock.unlock()
    }

    func validLanguage(now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent(), ttl: CFAbsoluteTime = 2.5) -> Locale.Language? {
        lock.lock()
        defer { lock.unlock() }
        guard let language, now - timestamp <= ttl else { return nil }
        return language
    }

    func clear() {
        lock.lock()
        language = nil
        timestamp = 0
        lock.unlock()
    }
}

// MARK: - Photos Library Picker Delegate

extension CameraTranslateViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider else { return }
        let srcLang = appState.cameraSourceLanguage
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            Self.loadDownsampledImageAndHeadStartOCR(from: provider, sourceLanguage: srcLang) { [weak self] image, ocrTask in
                guard let image else { return }
                Task { @MainActor [weak self] in
                    self?.presentFrozenPhoto(image, prefetchedOCRTask: ocrTask, hintedSourceLanguage: nil)
                }
            }
        } else if provider.canLoadObject(ofClass: UIImage.self) {
            Self.loadImage(from: provider) { [weak self] image in
                guard let image else { return }
                Task { @MainActor [weak self] in
                    self?.presentFrozenPhoto(image)
                }
            }
        }
    }

    private nonisolated static func loadDownsampledImageAndHeadStartOCR(
        from provider: NSItemProvider,
        sourceLanguage: TranslationLanguage,
        completion: @escaping @Sendable (UIImage?, Task<[CameraTextBlock], Never>?) -> Void
    ) {
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
            if let data, let image = UIImage.tersoFastDownsampled(from: data, maxDimension: 1440) {
                let ocrCG = UIImage.tersoFastDownsampledCGImage(from: data, maxDimension: 1024)
                let ocrTask: Task<[CameraTextBlock], Never>? = ocrCG.map { cg in
                    Task.detached(priority: .userInteractive) {
                        await VisionOCRService.recognizeBlocks(
                            fromCGImage: cg,
                            orientation: .up,
                            accurate: true,
                            sourceLanguage: sourceLanguage,
                            hintedSourceLanguage: nil,
                            maxBlocks: 120
                        )
                    }
                }
                completion(image, ocrTask)
                return
            }
            if provider.canLoadObject(ofClass: UIImage.self) {
                Self.loadImage(from: provider) { image in
                    completion(image, nil)
                }
            } else {
                completion(nil, nil)
            }
        }
    }

    private nonisolated static func loadImage(
        from provider: NSItemProvider,
        completion: @escaping @Sendable (UIImage?) -> Void
    ) {
        provider.loadObject(ofClass: UIImage.self) { object, _ in
            if let raw = object as? UIImage {
                completion(raw.tersoNormalizedUpright(maxDimension: 1440))
            } else {
                completion(nil)
            }
        }
    }
}
