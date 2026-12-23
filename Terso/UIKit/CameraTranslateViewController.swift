import AVFoundation
import PhotosUI
import UIKit

/// Native live camera translation screen (Apple Translate-inspired):
/// - Full-screen `AVCaptureVideoPreviewLayer` managed on a dedicated serial queue
/// - Strictly on-device Vision OCR + Apple `Translation` batch translation (ZERO cloud AI calls)
/// - Safe-area clipped AR translation overlay container so labels never overlap top/bottom bars
/// - Shutter capture & Photos import transition into `CameraFrozenViewController` for on-demand AI menu parsing
final class CameraTranslateViewController: UIViewController {
    private let appState: AppState
    private let observer = StateObserver()

    // MARK: - Camera Pipeline (owned on serial queue)
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "terso.camera.session")
    private let videoOutputQueue = DispatchQueue(label: "terso.camera.video", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    nonisolated(unsafe) private var interruptionObservers: [NSObjectProtocol] = []
    private var isSessionConfigured = false

    // MARK: - Live OCR Throttling (guarded by lock for videoOutputQueue access)
    private let frameGate = CameraFrameGate()
    private let localTranslationBridge = LocalTranslationBridge()
    private var liveBlocks: [CameraTextBlock] = []
    private var translationCache: [String: String] = [:]
    private var activeLiveTranslationTask: Task<Void, Never>?

    // MARK: - Camera Controls State
    private var isFlashOn = false
    private var zoomLevel: CGFloat = 1.0
    private var basePinchZoom: CGFloat = 1.0

    // MARK: - Views
    private let previewView = CameraPreviewView()
    private let arOverlayContainer = UIView()
    private let topBar = UIView()
    private let languagePill = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
    private let sourceLangButton = UIButton(type: .system)
    private let swapLangButton = UIButton(type: .system)
    private let targetLangButton = UIButton(type: .system)
    private let flashButton = UIButton(type: .system)
    private let bottomControls = UIView()
    private let albumButton = UIButton(type: .system)
    private let shutterButton = ShutterButton()
    private let zoomButton = UIButton(type: .system)
    private var permissionUnavailableView: UIContentUnavailableView?

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    init(appState: AppState) {
        self.appState = appState
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        interruptionObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        localTranslationBridge.attach(to: self)
        setupViews()
        setupGestures()
        setupInterruptionHandling()
        bindState()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        checkPermissionAndStartCamera()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        activeLiveTranslationTask?.cancel()
        localTranslationBridge.cancel()
        stopSession()
    }

    // MARK: - Layout Setup

    private func setupViews() {
        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewView.previewLayer.videoGravity = .resizeAspectFill
        view.addSubview(previewView)

        // Safe-area clipped overlay container strictly between topBar and bottomControls
        arOverlayContainer.translatesAutoresizingMaskIntoConstraints = false
        arOverlayContainer.clipsToBounds = true
        arOverlayContainer.isUserInteractionEnabled = false
        view.addSubview(arOverlayContainer)

        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)

        bottomControls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomControls)

        setupTopBarControls()
        setupBottomControls()

        NSLayoutConstraint.activate([
            previewView.topAnchor.constraint(equalTo: view.topAnchor),
            previewView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            previewView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            previewView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            topBar.heightAnchor.constraint(equalToConstant: 44),

            bottomControls.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            bottomControls.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            bottomControls.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -18),
            bottomControls.heightAnchor.constraint(equalToConstant: 76),

            // Strict safe zone so AR translation pills NEVER overlap shutter, album, or top bar
            arOverlayContainer.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 8),
            arOverlayContainer.bottomAnchor.constraint(equalTo: bottomControls.topAnchor, constant: -8),
            arOverlayContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            arOverlayContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func setupTopBarControls() {
        languagePill.layer.cornerRadius = 22
        languagePill.clipsToBounds = true
        languagePill.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(languagePill)

        sourceLangButton.showsMenuAsPrimaryAction = true
        sourceLangButton.tintColor = .white
        sourceLangButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        sourceLangButton.accessibilityIdentifier = "terso.cameraSourceLanguage"

        swapLangButton.setImage(
            UIImage(systemName: "arrow.left.arrow.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)),
            for: .normal
        )
        swapLangButton.tintColor = .white.withAlphaComponent(0.85)
        swapLangButton.accessibilityLabel = "互换语言"
        swapLangButton.addTarget(self, action: #selector(swapLanguagesTapped), for: .touchUpInside)

        targetLangButton.showsMenuAsPrimaryAction = true
        targetLangButton.tintColor = TersoTheme.uiAccent
        targetLangButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        targetLangButton.accessibilityIdentifier = "terso.cameraTargetLanguage"

        let pillStack = UIStackView(arrangedSubviews: [sourceLangButton, swapLangButton, targetLangButton])
        pillStack.axis = .horizontal
        pillStack.alignment = .center
        pillStack.spacing = 10
        pillStack.translatesAutoresizingMaskIntoConstraints = false
        languagePill.contentView.addSubview(pillStack)

        var flashConfig = UIButton.Configuration.filled()
        flashConfig.baseBackgroundColor = UIColor.black.withAlphaComponent(0.42)
        flashConfig.baseForegroundColor = .white
        flashConfig.cornerStyle = .capsule
        flashConfig.image = UIImage(systemName: "bolt.slash")
        flashButton.configuration = flashConfig
        flashButton.accessibilityLabel = "闪光灯"
        flashButton.translatesAutoresizingMaskIntoConstraints = false
        flashButton.addTarget(self, action: #selector(flashTapped), for: .touchUpInside)
        topBar.addSubview(flashButton)

        NSLayoutConstraint.activate([
            languagePill.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            languagePill.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            languagePill.heightAnchor.constraint(equalToConstant: 44),
            languagePill.trailingAnchor.constraint(lessThanOrEqualTo: flashButton.leadingAnchor, constant: -10),

            pillStack.leadingAnchor.constraint(equalTo: languagePill.contentView.leadingAnchor, constant: 16),
            pillStack.trailingAnchor.constraint(equalTo: languagePill.contentView.trailingAnchor, constant: -16),
            pillStack.topAnchor.constraint(equalTo: languagePill.contentView.topAnchor),
            pillStack.bottomAnchor.constraint(equalTo: languagePill.contentView.bottomAnchor),

            flashButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            flashButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            flashButton.widthAnchor.constraint(equalToConstant: 44),
            flashButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    private func setupBottomControls() {
        var albumConfig = UIButton.Configuration.filled()
        albumConfig.baseBackgroundColor = UIColor.black.withAlphaComponent(0.46)
        albumConfig.baseForegroundColor = .white
        albumConfig.cornerStyle = .capsule
        albumConfig.image = UIImage(systemName: "photo.on.rectangle")
        albumButton.configuration = albumConfig
        albumButton.accessibilityLabel = "相册"
        albumButton.accessibilityIdentifier = "terso.cameraAlbumButton"
        albumButton.translatesAutoresizingMaskIntoConstraints = false
        albumButton.addTarget(self, action: #selector(albumTapped), for: .touchUpInside)
        bottomControls.addSubview(albumButton)

        shutterButton.translatesAutoresizingMaskIntoConstraints = false
        shutterButton.accessibilityLabel = "拍照并定格翻译"
        shutterButton.accessibilityIdentifier = "terso.cameraShutterButton"
        shutterButton.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)
        bottomControls.addSubview(shutterButton)

        var zoomConfig = UIButton.Configuration.filled()
        zoomConfig.baseBackgroundColor = UIColor.black.withAlphaComponent(0.46)
        zoomConfig.baseForegroundColor = .white
        zoomConfig.cornerStyle = .capsule
        zoomConfig.title = "1×"
        zoomConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13, weight: .semibold)
            return out
        }
        zoomButton.configuration = zoomConfig
        zoomButton.accessibilityLabel = "切换焦距"
        zoomButton.translatesAutoresizingMaskIntoConstraints = false
        zoomButton.addTarget(self, action: #selector(zoomToggleTapped), for: .touchUpInside)
        bottomControls.addSubview(zoomButton)

        NSLayoutConstraint.activate([
            albumButton.leadingAnchor.constraint(equalTo: bottomControls.leadingAnchor),
            albumButton.centerYAnchor.constraint(equalTo: bottomControls.centerYAnchor),
            albumButton.widthAnchor.constraint(equalToConstant: 46),
            albumButton.heightAnchor.constraint(equalToConstant: 46),

            shutterButton.centerXAnchor.constraint(equalTo: bottomControls.centerXAnchor),
            shutterButton.centerYAnchor.constraint(equalTo: bottomControls.centerYAnchor),
            shutterButton.widthAnchor.constraint(equalToConstant: 72),
            shutterButton.heightAnchor.constraint(equalToConstant: 72),

            zoomButton.trailingAnchor.constraint(equalTo: bottomControls.trailingAnchor),
            zoomButton.centerYAnchor.constraint(equalTo: bottomControls.centerYAnchor),
            zoomButton.widthAnchor.constraint(equalToConstant: 44),
            zoomButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    private func setupGestures() {
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        view.addGestureRecognizer(pinch)
    }

    private func bindState() {
        observer.start { [weak self] in
            self?.syncLanguageButtons()
        }
    }

    private func syncLanguageButtons() {
        let src = appState.cameraSourceLanguage
        let dst = appState.cameraTargetLanguage
        sourceLangButton.setTitle(src.shortName, for: .normal)
        targetLangButton.setTitle(dst.shortName, for: .normal)

        sourceLangButton.menu = UIMenu(children: TranslationLanguage.sourceLanguages.map { lang in
            UIAction(title: lang.displayName, state: lang == src ? .on : .off) { [weak self] _ in
                self?.appState.cameraSourceLanguage = lang
                self?.translationCache.removeAll()
                self?.clearAROverlays()
            }
        })
        targetLangButton.menu = UIMenu(children: TranslationLanguage.concreteLanguages.map { lang in
            UIAction(title: lang.displayName, state: lang == dst ? .on : .off) { [weak self] _ in
                self?.appState.cameraTargetLanguage = lang
                self?.translationCache.removeAll()
                self?.clearAROverlays()
            }
        })
    }

    // MARK: - Camera Permissions & Lifecycle

    private func checkPermissionAndStartCamera() {
        guard AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil else {
            showUnavailableState(
                title: "相机不可用",
                buttonTitle: "从相册选择",
                action: { [weak self] in self?.albumTapped() }
            )
            return
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            hideUnavailableState()
            configureSessionIfNeededAndStart()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if granted {
                        self.hideUnavailableState()
                        self.configureSessionIfNeededAndStart()
                    } else {
                        self.showUnavailableState(
                            title: "需要相机权限",
                            buttonTitle: "系统设置",
                            action: { [weak self] in self?.appState.openSystemSettings() }
                        )
                    }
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

    private func showUnavailableState(title: String, buttonTitle: String, action: @escaping () -> Void) {
        if permissionUnavailableView == nil {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "camera.fill")
            config.imageProperties.tintColor = .secondaryLabel
            config.text = title
            config.textProperties.color = .white
            var btn = UIButton.Configuration.filled()
            btn.title = buttonTitle
            btn.baseBackgroundColor = TersoTheme.uiAccent
            config.button = btn
            config.buttonProperties.primaryAction = UIAction { _ in action() }
            let unavailable = UIContentUnavailableView(configuration: config)
            unavailable.translatesAutoresizingMaskIntoConstraints = false
            view.insertSubview(unavailable, belowSubview: topBar)
            NSLayoutConstraint.activate([
                unavailable.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                unavailable.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
                unavailable.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
                unavailable.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
            ])
            permissionUnavailableView = unavailable
        }
        shutterButton.isEnabled = false
        shutterButton.alpha = 0.45
        flashButton.isEnabled = false
        zoomButton.isEnabled = false
    }

    private func hideUnavailableState() {
        permissionUnavailableView?.removeFromSuperview()
        permissionUnavailableView = nil
        shutterButton.isEnabled = true
        shutterButton.alpha = 1.0
        flashButton.isEnabled = true
        zoomButton.isEnabled = true
    }

    private func configureSessionIfNeededAndStart() {
        previewView.previewLayer.session = session

        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.isSessionConfigured {
                self.session.beginConfiguration()
                self.session.sessionPreset = .photo

                if let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                   let input = try? AVCaptureDeviceInput(device: camera),
                   self.session.canAddInput(input) {
                    self.session.addInput(input)
                    self.videoInput = input
                }

                if self.session.canAddOutput(self.photoOutput) {
                    self.session.addOutput(self.photoOutput)
                    self.photoOutput.maxPhotoQualityPrioritization = .balanced
                }

                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                self.videoOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                ]
                self.videoOutput.setSampleBufferDelegate(self, queue: self.videoOutputQueue)
                if self.session.canAddOutput(self.videoOutput) {
                    self.session.addOutput(self.videoOutput)
                }

                self.session.commitConfiguration()
                self.isSessionConfigured = true

                if let device = self.videoInput?.device {
                    nonisolated(unsafe) let captureDevice = device
                    Task { @MainActor [weak self] in
                        self?.setupRotationCoordinator(device: captureDevice)
                    }
                }
            }

            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    private func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func setupRotationCoordinator(device: AVCaptureDevice) {
        let previewLayer = previewView.previewLayer
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator
        previewLayer.connection?.videoRotationAngle = coordinator.videoRotationAngleForHorizonLevelPreview
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] coord, _ in
            let angle = coord.videoRotationAngleForHorizonLevelPreview
            Task { @MainActor [weak self] in
                self?.previewView.previewLayer.connection?.videoRotationAngle = angle
            }
        }
    }

    private func setupInterruptionHandling() {
        let interrupted = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            self?.clearAROverlays()
        }
        interruptionObservers.append(interrupted)
    }

    // MARK: - Actions

    @objc private func swapLanguagesTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        appState.swapCameraLanguages()
        translationCache.removeAll()
        clearAROverlays()
    }

    @objc private func flashTapped() {
        isFlashOn.toggle()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        flashButton.configuration?.image = UIImage(systemName: isFlashOn ? "bolt.fill" : "bolt.slash")
        flashButton.configuration?.baseForegroundColor = isFlashOn ? TersoTheme.uiFavoriteGold : .white

        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoInput?.device, device.hasTorch else { return }
            try? device.lockForConfiguration()
            device.torchMode = self.isFlashOn ? .on : .off
            device.unlockForConfiguration()
        }
    }

    @objc private func zoomToggleTapped() {
        let target: CGFloat = zoomLevel < 1.5 ? 2.0 : 1.0
        applyZoom(target)
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            basePinchZoom = zoomLevel
        case .changed:
            applyZoom(basePinchZoom * recognizer.scale)
        default:
            break
        }
    }

    private func applyZoom(_ requested: CGFloat) {
        let clamped = min(max(requested, 1.0), 5.0)
        zoomLevel = clamped
        let label = clamped < 1.05 ? "1×" : String(format: "%.1f×", clamped).replacingOccurrences(of: ".0×", with: "×")
        zoomButton.configuration?.title = label

        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoInput?.device else { return }
            let maxFactor = min(device.activeFormat.videoMaxZoomFactor, 5.0)
            let finalFactor = min(clamped, maxFactor)
            try? device.lockForConfiguration()
            device.videoZoomFactor = max(1.0, finalFactor)
            device.unlockForConfiguration()
        }
    }

    @objc private func shutterTapped() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let settings = AVCapturePhotoSettings()
        if let device = videoInput?.device, device.hasFlash {
            settings.flashMode = isFlashOn ? .on : .off
        }
        let captureAngle = rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? 90
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            if let connection = self.photoOutput.connection(with: .video) {
                connection.videoRotationAngle = captureAngle
            }
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    @objc private func albumTapped() {
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func presentFrozenPhoto(_ image: UIImage) {
        let normalized = image.tersoNormalizedUpright(maxDimension: 1800)
        let frozenVC = CameraFrozenViewController(
            appState: appState,
            image: normalized,
            sourceLanguage: appState.cameraSourceLanguage,
            targetLanguage: appState.cameraTargetLanguage
        )
        frozenVC.modalPresentationStyle = .fullScreen
        present(frozenVC, animated: true)
    }

    // MARK: - AR Overlay Rendering (Strictly Clipped Inside Safe Zone)

    private func clearAROverlays() {
        liveBlocks.removeAll()
        arOverlayContainer.subviews.forEach { $0.removeFromSuperview() }
    }

    private func renderAROverlays(_ blocks: [CameraTextBlock]) {
        arOverlayContainer.subviews.forEach { $0.removeFromSuperview() }
        let fullBounds = previewView.bounds
        guard fullBounds.width > 0, fullBounds.height > 0 else { return }

        for block in blocks where block.translatedText != block.sourceText {
            // Convert normalized top-left camera rect into arOverlayContainer coordinates.
            let previewRect = CGRect(
                x: block.normalizedRect.minX * fullBounds.width,
                y: block.normalizedRect.minY * fullBounds.height,
                width: block.normalizedRect.width * fullBounds.width,
                height: block.normalizedRect.height * fullBounds.height
            )
            let localRect = previewView.convert(previewRect, to: arOverlayContainer)

            // Only render pills whose center falls inside the safe zone between top and bottom bars.
            guard arOverlayContainer.bounds.contains(CGPoint(x: localRect.midX, y: localRect.midY)) else {
                continue
            }

            let pill = UILabel()
            pill.text = " \(block.translatedText) "
            pill.font = .systemFont(ofSize: min(max(localRect.height * 0.62, 12), 20), weight: .semibold)
            pill.textColor = block.usesLightText ? .white : UIColor(white: 0.08, alpha: 1)
            pill.backgroundColor = UIColor(
                red: block.backgroundRed,
                green: block.backgroundGreen,
                blue: block.backgroundBlue,
                alpha: 0.92
            )
            pill.layer.cornerRadius = 6
            pill.clipsToBounds = true
            pill.textAlignment = .center
            pill.numberOfLines = 1
            pill.adjustsFontSizeToFitWidth = true
            pill.minimumScaleFactor = 0.65

            let fitted = pill.sizeThatFits(CGSize(width: arOverlayContainer.bounds.width - 24, height: max(localRect.height + 6, 24)))
            let finalW = max(localRect.width, min(fitted.width + 8, arOverlayContainer.bounds.width - 16))
            let finalH = max(localRect.height + 4, fitted.height + 4)
            let clampedX = min(max(8, localRect.midX - finalW / 2), arOverlayContainer.bounds.width - finalW - 8)
            let clampedY = min(max(4, localRect.midY - finalH / 2), arOverlayContainer.bounds.height - finalH - 4)
            pill.frame = CGRect(x: clampedX, y: clampedY, width: finalW, height: finalH)
            arOverlayContainer.addSubview(pill)
        }
    }
}

// MARK: - Live Video Frame OCR (On-device only, throttled, zero cloud calls)

extension CameraTranslateViewController: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        guard frameGate.tryBegin(now: now, minInterval: 0.7) else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            frameGate.finish()
            return
        }

        // Run Vision OCR synchronously on videoOutputQueue so CVPixelBuffer never crosses actor boundaries
        // and late frames are automatically dropped by `alwaysDiscardsLateVideoFrames`.
        let blocks = VisionOCRService.recognizeBlocks(from: pixelBuffer, orientation: .right, maxBlocks: 16)

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.frameGate.finish() }
            guard self.presentedViewController == nil else { return }

            if blocks.isEmpty {
                self.clearAROverlays()
                return
            }

            let src = self.appState.cameraSourceLanguage
            let dst = self.appState.cameraTargetLanguage

            // Translate uncached blocks using strictly on-device Apple Translation (zero cloud quota).
            var uncachedIndices: [Int] = []
            var uncachedTexts: [String] = []
            var resolvedBlocks = blocks

            for (i, block) in blocks.enumerated() {
                if let cached = self.translationCache[block.sourceText] {
                    resolvedBlocks[i].translatedText = cached
                } else {
                    uncachedIndices.append(i)
                    uncachedTexts.append(block.sourceText)
                }
            }

            if !uncachedTexts.isEmpty {
                #if DEBUG
                let fixtureOn = self.appState.debugFixtureEnabled
                #else
                let fixtureOn = false
                #endif
                let batch = await self.localTranslationBridge.translate(
                    texts: uncachedTexts,
                    source: src,
                    target: dst,
                    timeoutPerGroupSeconds: 2.5,
                    debugFixtureEnabled: fixtureOn
                )
                if batch.texts.count == uncachedTexts.count {
                    for (offset, idx) in uncachedIndices.enumerated() {
                        let out = batch.texts[offset]
                        if out != uncachedTexts[offset] {
                            self.translationCache[uncachedTexts[offset]] = out
                        }
                        resolvedBlocks[idx].translatedText = out
                    }
                }
            }

            self.liveBlocks = resolvedBlocks
            self.renderAROverlays(resolvedBlocks)
        }
    }
}

private final class CameraFrameGate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var lastTimestamp: CFAbsoluteTime = 0

    func tryBegin(now: CFAbsoluteTime, minInterval: CFAbsoluteTime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !busy, now - lastTimestamp >= minInterval else { return false }
        busy = true
        lastTimestamp = now
        return true
    }

    func finish() {
        lock.lock()
        busy = false
        lock.unlock()
    }
}

// MARK: - Photo Capture & Photos Library Delegates

extension CameraTranslateViewController: AVCapturePhotoCaptureDelegate, PHPickerViewControllerDelegate {
    nonisolated func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        guard error == nil,
              let data = photo.fileDataRepresentation(),
              let image = UIImage(data: data)
        else { return }

        Task { @MainActor [weak self] in
            self?.presentFrozenPhoto(image)
        }
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider,
              provider.canLoadObject(ofClass: UIImage.self)
        else { return }
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            guard let image = object as? UIImage else { return }
            Task { @MainActor [weak self] in
                self?.presentFrozenPhoto(image)
            }
        }
    }
}

// MARK: - Camera Preview & Apple-style Double-Ring Shutter Button

private final class CameraPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

private final class ShutterButton: UIControl {
    private let outerRing = UIView()
    private let innerCircle = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        outerRing.isUserInteractionEnabled = false
        outerRing.layer.borderColor = UIColor.white.cgColor
        outerRing.layer.borderWidth = 4
        outerRing.layer.cornerRadius = 36
        outerRing.translatesAutoresizingMaskIntoConstraints = false
        addSubview(outerRing)

        innerCircle.isUserInteractionEnabled = false
        innerCircle.backgroundColor = .white
        innerCircle.layer.cornerRadius = 29
        innerCircle.translatesAutoresizingMaskIntoConstraints = false
        addSubview(innerCircle)

        NSLayoutConstraint.activate([
            outerRing.topAnchor.constraint(equalTo: topAnchor),
            outerRing.bottomAnchor.constraint(equalTo: bottomAnchor),
            outerRing.leadingAnchor.constraint(equalTo: leadingAnchor),
            outerRing.trailingAnchor.constraint(equalTo: trailingAnchor),

            innerCircle.centerXAnchor.constraint(equalTo: centerXAnchor),
            innerCircle.centerYAnchor.constraint(equalTo: centerYAnchor),
            innerCircle.widthAnchor.constraint(equalToConstant: 58),
            innerCircle.heightAnchor.constraint(equalToConstant: 58),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(springDuration: 0.18, bounce: 0.2) {
                self.innerCircle.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.90, y: 0.90) : .identity
            }
        }
    }
}
