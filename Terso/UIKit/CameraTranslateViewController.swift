import AVFoundation
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Native live camera translation screen (Apple Translate-aligned):
/// - Native 4:3 portrait viewfinder (3:4 aspect ratio matching `.photo` sensor 1:1 with zero edge crop)
/// - Hardware optical/video stabilization + smooth continuous autofocus + tap-to-focus
/// - Bottom-centered Liquid Glass language capsule inside the 4:3 frame for effortless one-handed reach
/// - Clean bottom bar below the 4:3 frame: Album | Shutter | Torch
/// - Strictly on-device Vision OCR + Apple `Translation` batch translation with jitter-smoothed AR pills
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

    // MARK: - Live OCR Throttling & AR Pill Stabilization
    private let frameGate = CameraFrameGate()
    private let liveSourceLanguageLock = LiveCameraLanguageHolder()
    private let liveDetectedLanguageTracker = LiveDetectedLanguageTracker()
    private let localTranslationBridge = LocalTranslationBridge()
    private var liveBlocks: [CameraTextBlock] = []
    private var translationCache: [String: String] = [:]
    private var activeLiveTranslationTask: Task<Void, Never>?
    private var activeARPills: [String: UILabel] = [:]

    // MARK: - Camera Controls State
    private var isFlashOn = false
    private var zoomLevel: CGFloat = 1.0
    private var basePinchZoom: CGFloat = 1.0

    // MARK: - Views
    private let viewfinderContainer = UIView()
    private let previewView = CameraPreviewView()
    private let arOverlayContainer = UIView()
    private let focusIndicatorView = UIView()
    private let languagePill: UIVisualEffectView = {
        let glass = UIGlassEffect(style: .regular)
        glass.isInteractive = true
        return UIVisualEffectView(effect: glass)
    }()
    private let sourceLangButton = UIButton(type: .system)
    private let swapLangButton = UIButton(type: .system)
    private let targetLangButton = UIButton(type: .system)
    private let zoomButton = UIButton(type: .system)
    private let liveDownloadPackButton = UIButton(type: .system)
    private let bottomControls = UIView()
    private let albumButton = UIButton(type: .system)
    private let shutterButton = ShutterButton()
    private let flashButton = UIButton(type: .system)
    private var liveMissingLanguage: Locale.Language?
    private var isDownloadingLanguagePack = false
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
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        localTranslationBridge.attach(to: self)
        setupViews()
        setupGestures()
        setupInterruptionHandling()
        bindState()
        let initialTarget = appState.cameraTargetLanguage
        Task.detached(priority: .utility) {
            VisionOCRService.warmupIfNeeded()
            await LocalTranslationRuntimeCache.shared.warmupCommonLanguages(target: initialTarget)
        }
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

    // MARK: - Layout Setup (Native 4:3 Viewfinder + Bottom Language Pill)

    private func setupViews() {
        // Pure dark framing container holding the exact 3:4 (native 4:3 sensor) live preview
        viewfinderContainer.backgroundColor = .black
        viewfinderContainer.clipsToBounds = true
        viewfinderContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(viewfinderContainer)

        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewView.previewLayer.videoGravity = .resizeAspectFill
        viewfinderContainer.addSubview(previewView)

        // Safe-area clipped overlay container inside the 4:3 viewfinder, staying clear of bottom language pill
        arOverlayContainer.translatesAutoresizingMaskIntoConstraints = false
        arOverlayContainer.clipsToBounds = true
        arOverlayContainer.isUserInteractionEnabled = false
        viewfinderContainer.addSubview(arOverlayContainer)

        // Tap-to-focus subtle reticle inside viewfinder
        focusIndicatorView.layer.borderColor = UIColor.systemYellow.withAlphaComponent(0.9).cgColor
        focusIndicatorView.layer.borderWidth = 1.5
        focusIndicatorView.layer.cornerRadius = 10
        focusIndicatorView.alpha = 0
        focusIndicatorView.isUserInteractionEnabled = false
        focusIndicatorView.frame = CGRect(x: 0, y: 0, width: 64, height: 64)
        viewfinderContainer.addSubview(focusIndicatorView)

        // Top-center floating status pill inside 4:3 frame (only visible when an offline pack is missing)
        var dlCfg = UIButton.Configuration.glass()
        dlCfg.cornerStyle = .capsule
        dlCfg.image = UIImage(systemName: "arrow.down.circle")
        dlCfg.imagePadding = 6
        dlCfg.title = "下载离线语言包可实时翻译"
        dlCfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14)
        dlCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13, weight: .semibold)
            return out
        }
        liveDownloadPackButton.configuration = dlCfg
        liveDownloadPackButton.isHidden = true
        liveDownloadPackButton.addTarget(self, action: #selector(liveDownloadPackTapped), for: .touchUpInside)
        liveDownloadPackButton.translatesAutoresizingMaskIntoConstraints = false
        viewfinderContainer.addSubview(liveDownloadPackButton)

        setupLanguageCapsule()
        setupZoomButton()

        bottomControls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomControls)
        setupBottomControls()

        // Vertical centering helper guide between top safe area and bottom controls
        let stageGuide = UILayoutGuide()
        view.addLayoutGuide(stageGuide)

        // Native 4:3 portrait ratio (height = width * 4/3) at high priority, clamped to fit compact screens
        let aspect43 = viewfinderContainer.heightAnchor.constraint(
            equalTo: viewfinderContainer.widthAnchor,
            multiplier: 4.0 / 3.0
        )
        aspect43.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            bottomControls.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            bottomControls.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            bottomControls.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
            bottomControls.heightAnchor.constraint(equalToConstant: 78),

            stageGuide.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stageGuide.bottomAnchor.constraint(equalTo: bottomControls.topAnchor, constant: -8),
            stageGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stageGuide.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            viewfinderContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            viewfinderContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            viewfinderContainer.centerYAnchor.constraint(equalTo: stageGuide.centerYAnchor),
            viewfinderContainer.topAnchor.constraint(greaterThanOrEqualTo: stageGuide.topAnchor),
            viewfinderContainer.bottomAnchor.constraint(lessThanOrEqualTo: stageGuide.bottomAnchor),
            aspect43,

            previewView.topAnchor.constraint(equalTo: viewfinderContainer.topAnchor),
            previewView.bottomAnchor.constraint(equalTo: viewfinderContainer.bottomAnchor),
            previewView.leadingAnchor.constraint(equalTo: viewfinderContainer.leadingAnchor),
            previewView.trailingAnchor.constraint(equalTo: viewfinderContainer.trailingAnchor),

            liveDownloadPackButton.centerXAnchor.constraint(equalTo: viewfinderContainer.centerXAnchor),
            liveDownloadPackButton.topAnchor.constraint(equalTo: viewfinderContainer.topAnchor, constant: 14),

            // AR overlay stays strictly inside the 4:3 frame and above the bottom language pill
            arOverlayContainer.topAnchor.constraint(equalTo: viewfinderContainer.topAnchor, constant: 6),
            arOverlayContainer.bottomAnchor.constraint(equalTo: languagePill.topAnchor, constant: -8),
            arOverlayContainer.leadingAnchor.constraint(equalTo: viewfinderContainer.leadingAnchor),
            arOverlayContainer.trailingAnchor.constraint(equalTo: viewfinderContainer.trailingAnchor),
        ])
    }

    private func setupLanguageCapsule() {
        languagePill.layer.cornerRadius = 20
        languagePill.clipsToBounds = true
        languagePill.translatesAutoresizingMaskIntoConstraints = false
        viewfinderContainer.addSubview(languagePill)

        sourceLangButton.showsMenuAsPrimaryAction = true
        sourceLangButton.accessibilityIdentifier = "terso.cameraSourceLanguage"

        swapLangButton.setImage(
            UIImage(systemName: "arrow.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)),
            for: .normal
        )
        swapLangButton.tintColor = .white.withAlphaComponent(0.85)
        swapLangButton.accessibilityLabel = "互换语言"
        swapLangButton.addTarget(self, action: #selector(swapLanguagesTapped), for: .touchUpInside)

        targetLangButton.showsMenuAsPrimaryAction = true
        targetLangButton.accessibilityIdentifier = "terso.cameraTargetLanguage"

        let pillStack = UIStackView(arrangedSubviews: [sourceLangButton, swapLangButton, targetLangButton])
        pillStack.axis = .horizontal
        pillStack.alignment = .center
        pillStack.spacing = 10
        pillStack.translatesAutoresizingMaskIntoConstraints = false
        languagePill.contentView.addSubview(pillStack)

        NSLayoutConstraint.activate([
            languagePill.centerXAnchor.constraint(equalTo: viewfinderContainer.centerXAnchor),
            languagePill.bottomAnchor.constraint(equalTo: viewfinderContainer.bottomAnchor, constant: -14),
            languagePill.heightAnchor.constraint(equalToConstant: 40),
            languagePill.leadingAnchor.constraint(greaterThanOrEqualTo: viewfinderContainer.leadingAnchor, constant: 14),

            pillStack.leadingAnchor.constraint(equalTo: languagePill.contentView.leadingAnchor, constant: 14),
            pillStack.trailingAnchor.constraint(equalTo: languagePill.contentView.trailingAnchor, constant: -14),
            pillStack.topAnchor.constraint(equalTo: languagePill.contentView.topAnchor),
            pillStack.bottomAnchor.constraint(equalTo: languagePill.contentView.bottomAnchor),
        ])
    }

    private func setupZoomButton() {
        var zoomConfig = UIButton.Configuration.glass()
        zoomConfig.cornerStyle = .capsule
        zoomConfig.title = "1×"
        zoomConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        zoomConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        zoomButton.configuration = zoomConfig
        zoomButton.accessibilityLabel = "切换焦距"
        zoomButton.translatesAutoresizingMaskIntoConstraints = false
        zoomButton.addTarget(self, action: #selector(zoomToggleTapped), for: .touchUpInside)
        viewfinderContainer.addSubview(zoomButton)

        NSLayoutConstraint.activate([
            zoomButton.trailingAnchor.constraint(equalTo: viewfinderContainer.trailingAnchor, constant: -12),
            zoomButton.centerYAnchor.constraint(equalTo: languagePill.centerYAnchor),
            zoomButton.heightAnchor.constraint(equalToConstant: 36),
            zoomButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 38),
            languagePill.trailingAnchor.constraint(lessThanOrEqualTo: zoomButton.leadingAnchor, constant: -8),
        ])
    }

    private func setupBottomControls() {
        var albumConfig = UIButton.Configuration.glass()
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

        var flashConfig = UIButton.Configuration.glass()
        flashConfig.cornerStyle = .capsule
        flashConfig.image = UIImage(systemName: "flashlight.off.fill")
        flashButton.configuration = flashConfig
        flashButton.accessibilityLabel = "手电筒"
        flashButton.translatesAutoresizingMaskIntoConstraints = false
        flashButton.addTarget(self, action: #selector(flashTapped), for: .touchUpInside)
        bottomControls.addSubview(flashButton)

        NSLayoutConstraint.activate([
            flashButton.leadingAnchor.constraint(equalTo: bottomControls.leadingAnchor, constant: 4),
            flashButton.centerYAnchor.constraint(equalTo: bottomControls.centerYAnchor),
            flashButton.widthAnchor.constraint(equalToConstant: 48),
            flashButton.heightAnchor.constraint(equalToConstant: 48),

            shutterButton.centerXAnchor.constraint(equalTo: bottomControls.centerXAnchor),
            shutterButton.centerYAnchor.constraint(equalTo: bottomControls.centerYAnchor),
            shutterButton.widthAnchor.constraint(equalToConstant: 72),
            shutterButton.heightAnchor.constraint(equalToConstant: 72),

            albumButton.trailingAnchor.constraint(equalTo: bottomControls.trailingAnchor, constant: -4),
            albumButton.centerYAnchor.constraint(equalTo: bottomControls.centerYAnchor),
            albumButton.widthAnchor.constraint(equalToConstant: 48),
            albumButton.heightAnchor.constraint(equalToConstant: 48),
        ])
    }

    private func setupGestures() {
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        viewfinderContainer.addGestureRecognizer(pinch)

        let tapFocus = UITapGestureRecognizer(target: self, action: #selector(handleTapToFocus(_:)))
        tapFocus.cancelsTouchesInView = false
        previewView.addGestureRecognizer(tapFocus)
    }

    private func bindState() {
        observer.start { [weak self] in
            self?.syncLanguageButtons()
        }
    }

    private func configureLanguageMenuButton(_ button: UIButton, title: String) {
        var cfg = UIButton.Configuration.plain()
        cfg.title = title
        cfg.baseForegroundColor = .white
        cfg.image = UIImage(
            systemName: "chevron.up.chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )
        cfg.imagePlacement = .trailing
        cfg.imagePadding = 4
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 2, bottom: 4, trailing: 2)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 15, weight: .semibold)
            return out
        }
        button.configuration = cfg
    }

    private func syncLanguageButtons() {
        let src = appState.cameraSourceLanguage
        let dst = appState.cameraTargetLanguage
        liveSourceLanguageLock.set(src)
        configureLanguageMenuButton(sourceLangButton, title: src.shortName)
        configureLanguageMenuButton(targetLangButton, title: dst.shortName)

        sourceLangButton.menu = UIMenu(children: TranslationLanguage.sourceLanguages.map { lang in
            UIAction(title: lang.displayName, state: lang == src ? .on : .off) { [weak self] _ in
                self?.appState.cameraSourceLanguage = lang
                self?.liveDetectedLanguageTracker.clear()
                self?.translationCache.removeAll()
                self?.clearAROverlays()
            }
        })
        targetLangButton.menu = UIMenu(children: TranslationLanguage.concreteLanguages.map { lang in
            UIAction(title: lang.displayName, state: lang == dst ? .on : .off) { [weak self] _ in
                self?.appState.cameraTargetLanguage = lang
                self?.liveDetectedLanguageTracker.clear()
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
            Task { @MainActor [weak self] in
                let granted = await AVCaptureDevice.requestAccess(for: .video)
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
                    self.configureDeviceStabilizationAndFocus(camera)
                }

                if self.session.canAddOutput(self.photoOutput) {
                    self.session.addOutput(self.photoOutput)
                    // Speed prioritization skips multi-frame Deep Fusion/Smart HDR, cutting shutter latency ~450ms -> ~100ms.
                    self.photoOutput.maxPhotoQualityPrioritization = .speed
                    if let photoConn = self.photoOutput.connection(with: .video),
                       photoConn.isVideoStabilizationSupported {
                        photoConn.preferredVideoStabilizationMode = .auto
                    }
                }

                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                self.videoOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                ]
                self.videoOutput.setSampleBufferDelegate(self, queue: self.videoOutputQueue)
                if self.session.canAddOutput(self.videoOutput) {
                    self.session.addOutput(self.videoOutput)
                    // Enable low-latency standard video stabilization (OIS + EIS) on live OCR feed
                    if let videoConn = self.videoOutput.connection(with: .video),
                       videoConn.isVideoStabilizationSupported {
                        if let activeFormat = self.videoInput?.device.activeFormat,
                           activeFormat.isVideoStabilizationModeSupported(.standard) {
                            videoConn.preferredVideoStabilizationMode = .standard
                        } else {
                            videoConn.preferredVideoStabilizationMode = .auto
                        }
                    }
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

    /// Configures continuous smooth autofocus, auto-exposure, subject-area monitoring, and lens distortion correction.
    private nonisolated func configureDeviceStabilizationAndFocus(_ device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isSmoothAutoFocusSupported {
                device.isSmoothAutoFocusEnabled = true
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if device.isGeometricDistortionCorrectionSupported {
                device.isGeometricDistortionCorrectionEnabled = true
            }
            device.isSubjectAreaChangeMonitoringEnabled = true
            device.unlockForConfiguration()
        } catch {
            // Keep default capture device configuration if lock fails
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
        appState.swapCameraLanguages()
        liveDetectedLanguageTracker.clear()
        translationCache.removeAll()
        clearAROverlays()
    }

    @objc private func flashTapped() {
        isFlashOn.toggle()
        var cfg = isFlashOn ? UIButton.Configuration.prominentGlass() : UIButton.Configuration.glass()
        cfg.cornerStyle = .capsule
        cfg.image = UIImage(systemName: isFlashOn ? "flashlight.on.fill" : "flashlight.off.fill")
        if isFlashOn {
            cfg.baseBackgroundColor = TersoTheme.uiFavoriteGold
        }
        flashButton.configuration = cfg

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

    @objc private func handleTapToFocus(_ recognizer: UITapGestureRecognizer) {
        let pointInPreview = recognizer.location(in: previewView)
        // Ignore taps near the bottom language pill / zoom button
        if languagePill.frame.insetBy(dx: -8, dy: -8).contains(pointInPreview)
            || zoomButton.frame.insetBy(dx: -8, dy: -8).contains(pointInPreview) {
            return
        }

        let devicePoint = previewView.previewLayer.captureDevicePointConverted(fromLayerPoint: pointInPreview)
        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoInput?.device else { return }
            try? device.lockForConfiguration()
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = devicePoint
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                } else if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                }
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = devicePoint
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
            }
            device.unlockForConfiguration()
        }

        focusIndicatorView.center = pointInPreview
        focusIndicatorView.transform = CGAffineTransform(scaleX: 1.25, y: 1.25)
        focusIndicatorView.alpha = 1.0
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
            self.focusIndicatorView.transform = .identity
        } completion: { _ in
            UIView.animate(withDuration: 0.28, delay: 0.65, options: [.curveEaseIn]) {
                self.focusIndicatorView.alpha = 0
            }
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
        TersoHaptics.medium()
        let settings = AVCapturePhotoSettings()
        settings.photoQualityPrioritization = .speed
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

    @objc private func liveDownloadPackTapped() {
        guard !isDownloadingLanguagePack else { return }
        guard let lang = liveMissingLanguage else {
            appState.openSystemSettings()
            return
        }
        isDownloadingLanguagePack = true
        liveDownloadPackButton.isEnabled = false
        liveDownloadPackButton.configuration?.showsActivityIndicator = true
        localTranslationBridge.triggerLanguagePackDownload(
            source: lang,
            target: appState.cameraTargetLanguage,
            from: self
        ) { [weak self] outcome in
            guard let self else { return }
            self.isDownloadingLanguagePack = false
            self.liveDownloadPackButton.isEnabled = true
            self.liveDownloadPackButton.configuration?.showsActivityIndicator = false
            switch outcome {
            case .installed:
                self.liveMissingLanguage = nil
                self.liveDownloadPackButton.isHidden = true
                self.translationCache.removeAll()
                self.appState.showToast("离线语言包已就绪")
            case .unsupported:
                self.liveDownloadPackButton.isHidden = true
                self.appState.showToast("苹果系统暂不支持该语种离线包，拍照后可点「AI 翻译」")
            case .failedOrDismissed:
                self.appState.showToast("可在系统设置 → 翻译 → 已下载的语言中下载")
                self.appState.openSystemSettings()
            }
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

    // MARK: - Jitter-Smoothed AR Overlay Rendering (Strictly Inside 4:3 Safe Zone)

    private func clearAROverlays() {
        liveBlocks.removeAll()
        activeARPills.values.forEach { $0.removeFromSuperview() }
        activeARPills.removeAll()
    }

    private func renderAROverlays(_ blocks: [CameraTextBlock]) {
        let fullBounds = previewView.bounds
        guard fullBounds.width > 0, fullBounds.height > 0 else { return }

        var seenKeys = Set<String>()

        for block in blocks where block.translatedText != block.sourceText {
            let previewRect = CGRect(
                x: block.normalizedRect.minX * fullBounds.width,
                y: block.normalizedRect.minY * fullBounds.height,
                width: block.normalizedRect.width * fullBounds.width,
                height: block.normalizedRect.height * fullBounds.height
            )
            let localRect = previewView.convert(previewRect, to: arOverlayContainer)

            guard arOverlayContainer.bounds.contains(CGPoint(x: localRect.midX, y: localRect.midY)) else {
                continue
            }

            let key = block.sourceText
            seenKeys.insert(key)

            let targetHeight = max(localRect.height, 12)
            let maxW = min(localRect.width * 1.15 + 6, arOverlayContainer.bounds.width - 12)
            let finalW = max(localRect.width, min(maxW, arOverlayContainer.bounds.width - 12))
            let finalH = targetHeight + 2
            let clampedX = min(max(6, localRect.midX - finalW / 2), arOverlayContainer.bounds.width - finalW - 6)
            let clampedY = min(max(4, localRect.midY - finalH / 2), arOverlayContainer.bounds.height - finalH - 4)
            let desiredFrame = CGRect(x: clampedX, y: clampedY, width: finalW, height: finalH)

            if let existing = activeARPills[key] {
                existing.text = block.translatedText
                // Stabilize live pill position: ignore micro-jitter < 3pt, smoothly interpolate moderate motion
                let dx = abs(existing.frame.midX - desiredFrame.midX)
                let dy = abs(existing.frame.midY - desiredFrame.midY)
                let dw = abs(existing.frame.width - desiredFrame.width)
                let dh = abs(existing.frame.height - desiredFrame.height)
                if dx > 3.0 || dy > 3.0 || dw > 6.0 || dh > 4.0 {
                    let alpha: CGFloat = (dx > 40 || dy > 40) ? 1.0 : 0.45
                    let smoothed = CGRect(
                        x: existing.frame.origin.x + (desiredFrame.origin.x - existing.frame.origin.x) * alpha,
                        y: existing.frame.origin.y + (desiredFrame.origin.y - existing.frame.origin.y) * alpha,
                        width: existing.frame.width + (desiredFrame.width - existing.frame.width) * alpha,
                        height: existing.frame.height + (desiredFrame.height - existing.frame.height) * alpha
                    )
                    UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                        existing.frame = smoothed
                    }
                }
            } else {
                let pill = UILabel()
                pill.text = block.translatedText
                pill.font = .systemFont(ofSize: min(max(targetHeight * 0.72, 9), 18), weight: .semibold)
                pill.textColor = block.usesLightText ? .white : UIColor(white: 0.08, alpha: 1)
                pill.backgroundColor = UIColor(
                    red: block.backgroundRed,
                    green: block.backgroundGreen,
                    blue: block.backgroundBlue,
                    alpha: 0.92
                )
                pill.layer.cornerRadius = min(5, targetHeight * 0.25)
                pill.clipsToBounds = true
                pill.textAlignment = .center
                pill.numberOfLines = 1
                pill.adjustsFontSizeToFitWidth = true
                pill.minimumScaleFactor = 0.55
                pill.frame = desiredFrame
                pill.alpha = 0
                arOverlayContainer.addSubview(pill)
                activeARPills[key] = pill
                UIView.animate(withDuration: 0.16) {
                    pill.alpha = 1
                }
            }
        }

        // Remove stale pills no longer present in the stabilized frame
        for (key, pill) in activeARPills where !seenKeys.contains(key) {
            activeARPills.removeValue(forKey: key)
            pill.removeFromSuperview()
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
        guard frameGate.tryBegin(now: now, minInterval: 0.15) else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            frameGate.finish()
            return
        }

        let liveSource = liveSourceLanguageLock.get()
        let liveHint = liveSource.isAutoDetect ? liveDetectedLanguageTracker.validLanguage(now: now) : nil
        let blocks = VisionOCRService.recognizeBlocks(
            from: pixelBuffer,
            orientation: .right,
            sourceLanguage: liveSource,
            hintedSourceLanguage: liveHint,
            maxBlocks: 16
        )

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.frameGate.finish() }
            guard self.presentedViewController == nil, !self.isDownloadingLanguagePack else { return }

            if blocks.isEmpty {
                self.liveDetectedLanguageTracker.clear()
                self.clearAROverlays()
                return
            }

            let src = self.appState.cameraSourceLanguage
            let dst = self.appState.cameraTargetLanguage

            var uncachedIndices: [Int] = []
            var uncachedTexts: [String] = []
            var resolvedBlocks = blocks
            var cacheHitCount = 0

            for (i, block) in blocks.enumerated() {
                if let cached = self.translationCache[block.sourceText]
                    ?? LocalTranslationMemoryCache.shared.lookup(text: block.sourceText, source: src, target: dst) {
                    resolvedBlocks[i].translatedText = cached
                    self.translationCache[block.sourceText] = cached
                    cacheHitCount += 1
                } else if LocalTranslationBridge.isTranslatableOverlayText(block.sourceText) {
                    uncachedIndices.append(i)
                    uncachedTexts.append(block.sourceText)
                }
            }

            // Paint cached AR pills immediately (0ms) before translating newly visible lines.
            if cacheHitCount > 0 {
                self.liveBlocks = resolvedBlocks
                self.renderAROverlays(resolvedBlocks)
            }

            if !uncachedTexts.isEmpty {
                #if DEBUG
                let fixtureOn = self.appState.debugFixtureEnabled
                #else
                let fixtureOn = false
                #endif
                let uncachedIndicesSnapshot = uncachedIndices
                let uncachedTextsSnapshot = uncachedTexts
                var partialBlocks = resolvedBlocks
                let batch = await self.localTranslationBridge.translate(
                    texts: uncachedTexts,
                    source: src,
                    target: dst,
                    timeoutPerGroupSeconds: 1.5,
                    debugFixtureEnabled: fixtureOn,
                    onPartialUpdate: { [weak self] partialTexts in
                        guard let self, self.presentedViewController == nil else { return }
                        var didChange = false
                        for (offset, idx) in uncachedIndicesSnapshot.enumerated()
                        where partialTexts.indices.contains(offset) && partialBlocks.indices.contains(idx) {
                            let out = partialTexts[offset]
                            if out != uncachedTextsSnapshot[offset], partialBlocks[idx].translatedText != out {
                                partialBlocks[idx].translatedText = out
                                self.translationCache[uncachedTextsSnapshot[offset]] = out
                                didChange = true
                            }
                        }
                        if didChange {
                            self.liveBlocks = partialBlocks
                            self.renderAROverlays(partialBlocks)
                        }
                    }
                )
                if let dominant = batch.dominantDetectedLanguage {
                    self.liveDetectedLanguageTracker.record(dominant)
                }
                self.liveMissingLanguage = batch.missingSourceLanguage
                if let missingLang = batch.missingSourceLanguage, batch.missingLanguagePack {
                    let langName = LocalTranslationBridge.localizedLanguageName(for: missingLang)
                    self.liveDownloadPackButton.configuration?.title = "下载\(langName)离线包"
                    self.liveDownloadPackButton.isHidden = false
                } else {
                    self.liveDownloadPackButton.isHidden = true
                }
                if batch.texts.count == uncachedTexts.count {
                    for (offset, idx) in uncachedIndices.enumerated() {
                        let out = batch.texts[offset]
                        if out != uncachedTexts[offset] {
                            self.translationCache[uncachedTexts[offset]] = out
                        }
                        resolvedBlocks[idx].translatedText = out
                    }
                }
            } else {
                self.liveDownloadPackButton.isHidden = true
                if cacheHitCount > 0 {
                    return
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

private final class LiveCameraLanguageHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var language: TranslationLanguage = .autoDetect

    func set(_ newValue: TranslationLanguage) {
        lock.lock()
        language = newValue
        lock.unlock()
    }

    func get() -> TranslationLanguage {
        lock.lock()
        defer { lock.unlock() }
        return language
    }
}

/// Thread-safe tracker storing the dominant scene language detected in live camera frames (valid for 2.5s)
/// so subsequent live frames and shutter captures skip blind 18-language Vision auto-detection.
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

// MARK: - Photo Capture & Photos Library Delegates

extension CameraTranslateViewController: AVCapturePhotoCaptureDelegate, PHPickerViewControllerDelegate {
    nonisolated func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        guard error == nil, let data = photo.fileDataRepresentation() else { return }
        let srcLang = liveSourceLanguageLock.get()
        let hintedLang = srcLang.isAutoDetect ? liveDetectedLanguageTracker.validLanguage() : nil

        // Hardware dual-size ImageIO decode + head-start OCR on `.userInteractive` queue BEFORE presenting,
        // so OCR runs completely in parallel with the cross-dissolve transition (~300–500ms saved).
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            guard let displayImage = UIImage.tersoFastDownsampled(from: data, maxDimension: 1440)
                ?? UIImage(data: data)
            else { return }
            let ocrCGImage = UIImage.tersoFastDownsampledCGImage(from: data, maxDimension: 1024)
            let prefetchedOCRTask: Task<[CameraTextBlock], Never>? = ocrCGImage.map { cg in
                Task.detached(priority: .userInteractive) {
                    await VisionOCRService.recognizeBlocks(
                        fromCGImage: cg,
                        orientation: .up,
                        accurate: true,
                        sourceLanguage: srcLang,
                        hintedSourceLanguage: hintedLang,
                        maxBlocks: 120
                    )
                }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.presentFrozenPhoto(
                    displayImage,
                    prefetchedOCRTask: prefetchedOCRTask,
                    hintedSourceLanguage: hintedLang,
                    initialLiveBlocks: self.liveBlocks
                )
            }
        }
    }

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

// MARK: - Camera Preview & Apple-style Liquid Glass Shutter Button

private final class CameraPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

private final class ShutterButton: UIControl {
    private let glassHalo: UIVisualEffectView = {
        let glass = UIGlassEffect(style: .regular)
        glass.isInteractive = true
        return UIVisualEffectView(effect: glass)
    }()
    private let innerRing = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)

        glassHalo.isUserInteractionEnabled = false
        glassHalo.layer.cornerRadius = 36
        glassHalo.clipsToBounds = true
        glassHalo.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassHalo)

        innerRing.isUserInteractionEnabled = false
        innerRing.backgroundColor = .clear
        innerRing.layer.borderColor = UIColor.white.cgColor
        innerRing.layer.borderWidth = 3.5
        innerRing.layer.cornerRadius = 22
        innerRing.translatesAutoresizingMaskIntoConstraints = false
        glassHalo.contentView.addSubview(innerRing)

        NSLayoutConstraint.activate([
            glassHalo.topAnchor.constraint(equalTo: topAnchor),
            glassHalo.bottomAnchor.constraint(equalTo: bottomAnchor),
            glassHalo.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassHalo.trailingAnchor.constraint(equalTo: trailingAnchor),

            innerRing.centerXAnchor.constraint(equalTo: glassHalo.contentView.centerXAnchor),
            innerRing.centerYAnchor.constraint(equalTo: glassHalo.contentView.centerYAnchor),
            innerRing.widthAnchor.constraint(equalToConstant: 44),
            innerRing.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(springDuration: 0.18, bounce: 0.2) {
                self.innerRing.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.88, y: 0.88) : .identity
            }
        }
    }
}
