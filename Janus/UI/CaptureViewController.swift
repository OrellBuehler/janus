@preconcurrency import AVFoundation
import JanusKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

final class CaptureViewController: UIViewController {
    private enum Drag {
        case pip
        case divider
        case crop(Int)
    }

    private enum PinchAxis {
        case horizontal
        case vertical
        case uniform
    }

    private let engine: CaptureEngine
    private let previewView = PreviewView()
    private let badge = UILabel()
    private let badgeContainer = UIView()
    private let timerLabel = UILabel()
    private let noticeLabel = ChipLabel()
    private let shutter = UIButton(type: .custom)
    private let shutterCore = UIView()
    private var shutterCoreSize: NSLayoutConstraint?
    private let photoButton = UIButton(type: .system)
    private let libraryButton = UIButton(type: .system)
    private let settingsButton = UIButton(type: .system)
    private let controls = UIStackView()
    private let layoutButton = UIButton(type: .system)
    private let swapButton = UIButton(type: .system)
    private let sideControls = UIStackView()
    private var deniedView: UIView?
    private var sleepView: UIView?
    private var sleepTask: Task<Void, Never>?
    private var powerTask: Task<Void, Never>?

    private var snapshot = EngineSnapshot()
    private var drag: Drag?
    private let pipHandle = HandleView()
    private var resizeCorner: PiPCorner?
    private var pinchAxis = PinchAxis.uniform
    private var pinchedPiP = false
    /// The small picture stays in place and gestures on it choose which part of its camera it shows.
    private var isChoosingSection = false
    private let sectionBar = SectionBar(frame: CGRect(origin: .zero, size: SectionBar.size))
    private let sectionOutline = UIView()
    private var lastNoticeID = 0
    private var timer: Timer?
    private var noticeTask: Task<Void, Never>?

    private static let hintShownKey = "hint.gestures.shown"
    private static let sectionHintShownKey = "hint.section.shown"
    private static let pinchAxisRatio = 1.5

    init(engine: CaptureEngine) {
        self.engine = engine
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var prefersStatusBarHidden: Bool {
        true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        buildPreview()
        buildBadge()
        buildControls()
        buildSideControls()
        buildGestures()
        engine.setPreview(previewView.metalLayer)
        engine.observe { [weak self] snapshot in
            self?.apply(snapshot)
        }
        requestAccessAndStart()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(recheckAccess),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        let touches = TouchObserver { [weak self] in self?.restartSleepTimer() }
        touches.cancelsTouchesInView = false
        touches.delaysTouchesEnded = false
        view.addGestureRecognizer(touches)
        restartSleepTimer()
        logPower()
    }

    /// Once a minute while the cameras run: heat, battery and screen, to see in the export what a session costs.
    private func logPower() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        powerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if sleepView == nil, UIApplication.shared.applicationState == .active {
                    let battery = Int((UIDevice.current.batteryLevel * 100).rounded())
                    let brightness = Int((view.window?.screen.brightness ?? 0) * 100)
                    let heat = ProcessInfo.processInfo.thermalState.rawValue
                    let saver = ProcessInfo.processInfo.isLowPowerModeEnabled
                    let state = snapshot.isRecording ? "recording" : "idle"
                    Diagnostics.shared.log(
                        "power",
                        "\(state) battery \(battery)% thermal \(heat) brightness \(brightness)% lowPowerMode \(saver)"
                    )
                }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    // MARK: Sleep

    /// Two running cameras heat the phone and drain the battery: left alone, they stop until the next touch.
    private func restartSleepTimer() {
        sleepTask?.cancel()
        guard let delay = AppEnvironment.sleepDelay, sleepView == nil else { return }
        sleepTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            pauseCameras()
        }
    }

    private func pauseCameras() {
        guard sleepView == nil, deniedView == nil, SettingsStore.shared.settings.lowPowerPreview else { return }
        // Not now, later: a recording runs, the cameras are still starting, or another screen is open (settings,
        // the library and an export keep the cameras, since a settings change restarts them anyway).
        guard !snapshot.isRecording, !snapshot.isStarting, snapshot.isReady, presentedViewController == nil else {
            restartSleepTimer()
            return
        }
        let cover = UIControl()
        cover.backgroundColor = UIColor.black.withAlphaComponent(0.85)
        cover.frame = view.bounds
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.accessibilityIdentifier = "capture.sleep"
        cover.isAccessibilityElement = true
        cover.accessibilityLabel = L10n.tr("capture.sleep")
        cover.accessibilityTraits = .button
        cover.addTarget(self, action: #selector(wake), for: .touchUpInside)
        let label = UILabel()
        label.text = L10n.tr("capture.sleep")
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: cover.leadingAnchor, constant: 32),
            label.trailingAnchor.constraint(equalTo: cover.trailingAnchor, constant: -32),
        ])
        view.addSubview(cover)
        sleepView = cover
        engine.suspend()
    }

    @objc private func wake() {
        guard let cover = sleepView else { return }
        cover.removeFromSuperview()
        sleepView = nil
        engine.resume()
        restartSleepTimer()
    }

    // MARK: Views

    private func buildPreview() {
        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewView.isAccessibilityElement = true
        previewView.accessibilityIdentifier = "capture.preview"
        if !AppEnvironment.isUITest {
            // VoiceOver cannot double-tap or long-press the preview: the same actions by name.
            previewView.accessibilityLabel = L10n.tr("capture.preview")
            previewView.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: L10n.tr("capture.swap")) { [weak self] _ in
                    self?.handleDoubleTap()
                    return true
                },
                UIAccessibilityCustomAction(name: L10n.tr("capture.layout.title")) { [weak self] _ in
                    self?.presentLayouts()
                    return true
                },
                UIAccessibilityCustomAction(name: L10n.tr("capture.section.title")) { [weak self] _ in
                    guard let self else { return false }
                    setChoosingSection(!isChoosingSection)
                    return true
                },
            ]
        }
        view.addSubview(previewView)
        NSLayoutConstraint.activate([
            previewView.topAnchor.constraint(equalTo: view.topAnchor),
            previewView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            previewView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            previewView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        buildPiPHandle()
        buildSectionControls()
    }

    private func buildSectionControls() {
        sectionOutline.isUserInteractionEnabled = false
        sectionOutline.layer.borderWidth = 2
        sectionOutline.layer.borderColor = UIColor.systemYellow.cgColor
        sectionOutline.isHidden = true
        view.insertSubview(sectionOutline, aboveSubview: previewView)
        sectionBar.isHidden = true
        sectionBar.onSelect = { [weak self] position in self?.showSection(position) }
        sectionBar.onDone = { [weak self] in self?.setChoosingSection(false) }
        view.insertSubview(sectionBar, aboveSubview: sectionOutline)
    }

    private func setChoosingSection(_ choosing: Bool) {
        isChoosingSection = choosing && snapshot.mode == .dual && engine.layout.pipIndex != nil
        updatePreviewValue()
        guard isChoosingSection, !UserDefaults.standard.bool(forKey: Self.sectionHintShownKey),
              !AppEnvironment.isUITest
        else { return }
        UserDefaults.standard.set(true, forKey: Self.sectionHintShownKey)
        display(L10n.tr("capture.section.hint"), seconds: 6)
    }

    private func showSection(_ position: Double) {
        guard let index = engine.layout.pipIndex else { return }
        let camera = engine.layout.panes[index].camera
        guard let aspect = sourceAspect(for: camera) else { return }
        let canvasAspect = snapshot.canvas.aspect
        let mirrored = isMirrored(camera)
        update {
            $0.setCropSection(
                position,
                paneAt: index,
                canvasAspect: canvasAspect,
                sourceAspect: aspect,
                mirrored: mirrored
            )
        }
    }

    /// The outline lies on the small picture, the buttons beside it on the side with more room.
    private func layoutSectionControls() {
        let layout = engine.layout
        guard isChoosingSection, snapshot.mode == .dual, let index = layout.pipIndex else {
            isChoosingSection = false
            sectionOutline.isHidden = true
            sectionBar.isHidden = true
            return
        }
        let pane = layout.panes[index]
        let mapping = mapping
        let shown = mapping.viewRect(canvas: pane.frame)
        let size = previewView.bounds.size
        let frame = CGRect(
            x: previewView.frame.minX + shown.x * size.width,
            y: previewView.frame.minY + shown.y * size.height,
            width: shown.width * size.width,
            height: shown.height * size.height
        )
        sectionOutline.isHidden = false
        sectionOutline.frame = frame
        sectionOutline.layer.cornerRadius = pane.radius(width: frame.width, height: frame.height)

        let axis = sourceAspect(for: pane.camera).flatMap { aspect in
            pane.cropAxis(canvasAspect: snapshot.canvas.aspect, sourceAspect: aspect)
        }
        sectionBar.isHidden = false
        sectionBar.show(axis: axis, quarterTurns: mapping.quarterTurns)
        let half = SectionBar.size.height / 2
        let above = frame.minY - 12 - half
        let below = frame.maxY + 12 + half
        let top = badgeContainer.frame.maxY + 12 + half
        let bottom = sideControls.frame.minY - 12 - half
        let wanted = frame.midY > previewView.frame.midY ? above : below
        sectionBar.center = CGPoint(x: previewView.frame.midX, y: max(top, min(wanted, bottom)))
    }

    private func buildPiPHandle() {
        pipHandle.image = UIImage(
            systemName: "arrow.up.left.and.arrow.down.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        )
        pipHandle.tintColor = .white
        pipHandle.contentMode = .center
        pipHandle.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        pipHandle.layer.cornerRadius = 15
        pipHandle.layer.borderWidth = 1
        pipHandle.layer.borderColor = UIColor.white.withAlphaComponent(0.7).cgColor
        pipHandle.isUserInteractionEnabled = true
        pipHandle.isAccessibilityElement = true
        pipHandle.accessibilityIdentifier = "capture.pipHandle"
        pipHandle.accessibilityLabel = L10n.tr("capture.pipHandle")
        pipHandle.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
        pipHandle.isHidden = true
        pipHandle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handleResize)))
        view.insertSubview(pipHandle, aboveSubview: previewView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutPiPHandle()
        layoutSectionControls()
    }

    /// The handle sits on the corner of the small picture that points to the middle of the canvas.
    private func layoutPiPHandle() {
        let layout = engine.layout
        guard snapshot.mode == .dual, snapshot.isReady, !isChoosingSection, let index = layout.pipIndex,
              let corner = resizeCorner ?? layout.pipResizeCorner
        else {
            pipHandle.isHidden = true
            return
        }
        let frame = layout.panes[index].frame
        let mapping = mapping
        let point = mapping.viewRect(canvas: LayoutRect(
            x: corner.isRight ? frame.maxX : frame.x,
            y: corner.isBottom ? frame.maxY : frame.y,
            width: 0,
            height: 0
        ))
        let pane = mapping.viewRect(canvas: frame)
        let size = previewView.bounds.size
        pipHandle.isHidden = false
        // On a picture that spans the screen the corner is on its edge: the handle stays where a finger gets it.
        let reach = previewView.frame.insetBy(dx: 20, dy: 20)
        pipHandle.center = CGPoint(
            x: max(reach.minX, min(previewView.frame.minX + point.x * size.width, reach.maxX)),
            y: max(reach.minY, min(previewView.frame.minY + point.y * size.height, reach.maxY))
        )
        let right = point.x > pane.x + pane.width / 2
        let below = point.y > pane.y + pane.height / 2
        pipHandle.transform = right == below ? .identity : CGAffineTransform(rotationAngle: .pi / 2)
    }

    @objc private func handleResize(_ recognizer: UIPanGestureRecognizer) {
        guard snapshot.mode == .dual else { return }
        switch recognizer.state {
        case .began:
            resizeCorner = engine.layout.pipResizeCorner
        case .changed:
            let translation = recognizer.translation(in: previewView)
            recognizer.setTranslation(.zero, in: previewView)
            let size = previewView.bounds.size
            guard size.width > 0, size.height > 0, let corner = resizeCorner else { return }
            let delta = mapping.canvasDelta(view: LayoutPoint(
                x: Double(translation.x / size.width),
                y: Double(translation.y / size.height)
            ))
            let aspect = snapshot.canvas.aspect
            update { $0.resizePiP(corner: corner, by: delta, canvasAspect: aspect) }
        case .ended, .cancelled, .failed:
            resizeCorner = nil
            let insets = snapInsets
            let aspect = snapshot.canvas.aspect
            update { $0.settlePiP(canvasAspect: aspect, insets: insets) }
        default:
            break
        }
    }

    private func buildBadge() {
        badgeContainer.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        badgeContainer.layer.cornerRadius = 12
        badgeContainer.layer.cornerCurve = .continuous
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false
        badge.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
            maximumPointSize: 22
        )
        badge.adjustsFontForContentSizeCategory = true
        badge.textColor = .white
        badge.accessibilityIdentifier = "capture.badge"
        badge.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.addSubview(badge)
        view.addSubview(badgeContainer)

        timerLabel.font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 15, weight: .semibold),
            maximumPointSize: 22
        )
        timerLabel.adjustsFontForContentSizeCategory = true
        timerLabel.textColor = .white
        timerLabel.backgroundColor = UIColor.systemRed.withAlphaComponent(0.85)
        timerLabel.textAlignment = .center
        timerLabel.layer.cornerRadius = 6
        timerLabel.layer.masksToBounds = true
        timerLabel.isHidden = true
        timerLabel.accessibilityIdentifier = "capture.timer"
        timerLabel.accessibilityLabel = L10n.tr("capture.timer")
        timerLabel.accessibilityTraits = [.staticText, .updatesFrequently]
        timerLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(timerLabel)

        noticeLabel.font = .preferredFont(forTextStyle: .footnote)
        noticeLabel.adjustsFontForContentSizeCategory = true
        noticeLabel.textColor = .white
        noticeLabel.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        noticeLabel.textAlignment = .center
        noticeLabel.numberOfLines = 0
        noticeLabel.layer.masksToBounds = true
        noticeLabel.alpha = 0
        noticeLabel.isUserInteractionEnabled = true
        noticeLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissNotice)))
        noticeLabel.accessibilityIdentifier = "capture.notice"
        noticeLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(noticeLabel)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            badgeContainer.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            badgeContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            badge.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 5),
            badge.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -5),
            badge.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 10),
            badge.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -10),
            timerLabel.topAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: 8),
            timerLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            timerLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
            timerLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 26),
            noticeLabel.topAnchor.constraint(equalTo: timerLabel.bottomAnchor, constant: 8),
            noticeLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            noticeLabel.widthAnchor.constraint(lessThanOrEqualTo: guide.widthAnchor, constant: -40),
        ])
    }

    private func configure(_ button: UIButton, symbol: String, size: CGFloat, identifier: String, label: String) {
        var configuration = UIButton.Configuration.glass()
        configuration.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: size * 0.4, weight: .medium)
        )
        configuration.baseForegroundColor = .white
        configuration.cornerStyle = .capsule
        button.configuration = configuration
        button.accessibilityIdentifier = identifier
        button.accessibilityLabel = label
        button.widthAnchor.constraint(equalToConstant: size).isActive = true
        button.heightAnchor.constraint(equalToConstant: size).isActive = true
    }

    private func buildControls() {
        configure(
            libraryButton,
            symbol: "photo.on.rectangle",
            size: 52,
            identifier: "capture.library",
            label: L10n.tr("capture.library")
        )
        configure(
            photoButton,
            symbol: "camera.fill",
            size: 52,
            identifier: "capture.photo",
            label: L10n.tr("capture.photo")
        )
        configure(
            swapButton,
            symbol: "arrow.triangle.2.circlepath",
            size: 52,
            identifier: "capture.swap",
            label: L10n.tr("capture.swap")
        )
        configure(
            settingsButton,
            symbol: "gearshape.fill",
            size: 52,
            identifier: "capture.settings",
            label: L10n.tr("capture.settings")
        )
        buildShutter()
        libraryButton.addTarget(self, action: #selector(openLibrary), for: .touchUpInside)
        photoButton.addTarget(self, action: #selector(takePhoto), for: .touchUpInside)
        shutter.addTarget(self, action: #selector(toggleRecording), for: .touchUpInside)
        swapButton.addTarget(self, action: #selector(swapButtonTapped), for: .touchUpInside)
        settingsButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)

        // The record button sits in the middle of the screen, two glass buttons on each side of it.
        controls.axis = .horizontal
        controls.alignment = .center
        controls.distribution = .equalCentering
        controls.translatesAutoresizingMaskIntoConstraints = false
        for button in [libraryButton, photoButton, shutter, swapButton, settingsButton] {
            controls.addArrangedSubview(button)
        }
        view.addSubview(controls)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            controls.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            controls.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -10),
            controls.heightAnchor.constraint(equalToConstant: 88),
        ])
    }

    private func buildShutter() {
        shutter.accessibilityIdentifier = "capture.shutter"
        shutter.accessibilityLabel = L10n.tr("capture.record")
        shutter.accessibilityValue = "idle"
        shutter.layer.cornerRadius = 39
        shutter.layer.borderWidth = 4
        shutter.layer.borderColor = UIColor.white.cgColor
        shutterCore.backgroundColor = .systemRed
        shutterCore.isUserInteractionEnabled = false
        shutterCore.layer.cornerCurve = .continuous
        shutterCore.layer.cornerRadius = 31
        shutterCore.translatesAutoresizingMaskIntoConstraints = false
        shutter.addSubview(shutterCore)
        let width = shutterCore.widthAnchor.constraint(equalToConstant: 62)
        shutterCoreSize = width
        NSLayoutConstraint.activate([
            shutter.widthAnchor.constraint(equalToConstant: 78),
            shutter.heightAnchor.constraint(equalToConstant: 78),
            shutterCore.centerXAnchor.constraint(equalTo: shutter.centerXAnchor),
            shutterCore.centerYAnchor.constraint(equalTo: shutter.centerYAnchor),
            width,
            shutterCore.heightAnchor.constraint(equalTo: shutterCore.widthAnchor),
        ])
    }

    /// A red disc while idle, a rounded square while recording, like the system camera.
    private func updateShutter(recording: Bool) {
        shutterCoreSize?.constant = recording ? 30 : 62
        UIView.animate(withDuration: 0.2) {
            self.shutterCore.layer.cornerRadius = recording ? 8 : 31
            self.shutter.layoutIfNeeded()
        }
    }

    private func buildSideControls() {
        configure(
            layoutButton,
            symbol: "rectangle.on.rectangle",
            size: 48,
            identifier: "capture.layoutButton",
            label: L10n.tr("capture.layout.title")
        )
        layoutButton.addTarget(self, action: #selector(layoutButtonTapped), for: .touchUpInside)
        sideControls.axis = .vertical
        sideControls.spacing = 12
        sideControls.alignment = .center
        sideControls.translatesAutoresizingMaskIntoConstraints = false
        sideControls.addArrangedSubview(layoutButton)
        view.addSubview(sideControls)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            sideControls.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            sideControls.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -16),
        ])
    }

    private func buildGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch))
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.require(toFail: doubleTap)
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress))
        for recognizer in [pan, pinch, tap, doubleTap, longPress] {
            previewView.addGestureRecognizer(recognizer)
        }
    }

    // MARK: State

    private func apply(_ snapshot: EngineSnapshot) {
        let wasRecording = self.snapshot.isRecording
        self.snapshot = snapshot
        if let active = snapshot.active {
            previewView.configure(range: active.range)
            let range = active.range == .hlg ? "HDR" : "SDR"
            let mode = L10n.tr(snapshot.mode == .dual ? "capture.mode.dual" : "capture.mode.single")
            var text = "\(active.rung.label) · \(range) · \(mode)"
            if snapshot.thermal >= .serious {
                text = "▲ " + text
            }
            badge.text = text
        } else {
            badge.text = L10n.tr(snapshot.isReady ? "capture.badge.none" : "capture.badge.starting")
        }
        badge.textColor = snapshot.thermal >= .serious || snapshot.fellBack ? .systemYellow : .white

        if snapshot.isRecording != wasRecording {
            updateShutter(recording: snapshot.isRecording)
            shutter.accessibilityValue = snapshot.isRecording ? "recording" : "idle"
            shutter.accessibilityLabel = L10n.tr(snapshot.isRecording ? "capture.stop" : "capture.record")
            // A recording nobody touches must not end because the screen locks.
            UIApplication.shared.isIdleTimerDisabled = snapshot.isRecording
            restartSleepTimer()
            settingsButton.isEnabled = !snapshot.isRecording
            libraryButton.isEnabled = !snapshot.isRecording
            timerLabel.isHidden = !snapshot.isRecording
            timer?.invalidate()
            timer = nil
            if snapshot.isRecording {
                updateTimer()
                timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.updateTimer() }
                }
            }
        }
        shutter.isEnabled = snapshot.isReady && !snapshot.isStarting
        shutter.alpha = shutter.isEnabled ? 1 : 0.4
        photoButton.isEnabled = snapshot.isReady && !snapshot.isStarting
        layoutButton.isHidden = snapshot.mode != .dual
        // One camera at a time, shown once or twice: swapping changes the camera, not during a recording.
        let swapsPictures = snapshot.mode == .dual && snapshot.shownTwice == nil
        swapButton.isEnabled = swapsPictures || !snapshot.isRecording
        if snapshot.noticeID != lastNoticeID, let notice = snapshot.notice {
            lastNoticeID = snapshot.noticeID
            show(notice)
        }
        updatePreviewValue()
        showHintIfNeeded()
    }

    private func updateTimer() {
        guard let start = snapshot.recordingStart else { return }
        let seconds = Int(Date().timeIntervalSince(start))
        timerLabel.text = String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private func updatePreviewValue() {
        layoutSectionControls()
        layoutPiPHandle()
        guard AppEnvironment.isUITest else {
            previewView.accessibilityValue = switch engine.layout.preset {
            case .pip: L10n.tr("capture.layout.pip")
            case .sideBySide: L10n.tr("capture.layout.sideBySide")
            case .topBottom: L10n.tr("capture.layout.topBottom")
            }
            return
        }
        let layout = engine.layout
        let frames = layout.panes.map { pane in
            String(
                format: "%@:%.3f,%.3f,%.3f,%.3f,%.2f,%.3f,%.3f",
                pane.camera.rawValue,
                pane.frame.x,
                pane.frame.y,
                pane.frame.width,
                pane.frame.height,
                pane.cropZoom,
                pane.cropCenter.x,
                pane.cropCenter.y
            )
        }
        previewView.accessibilityValue = ([layout.preset.rawValue, layout.primary.rawValue] + frames)
            .joined(separator: "|")
    }

    private func show(_ notice: EngineNotice) {
        let text: String = switch notice {
        case .thermalWarning: L10n.tr("notice.thermal.warning")
        case .thermalStepDown: L10n.tr("notice.thermal.stepDown")
        case .thermalFrameRateLowered: L10n.tr("notice.thermal.frameRate")
        case .thermalShutdown: L10n.tr("notice.thermal.shutdown")
        case .interrupted: L10n.tr("notice.interrupted")
        case .stopped(.thermal): L10n.tr("notice.stopped.thermal")
        case .stopped(.interrupted): L10n.tr("notice.stopped.interrupted")
        case .stopped(.lowStorage): L10n.tr("notice.stopped.lowStorage")
        case let .stopped(.failed(message)): L10n.format("notice.stopped.failed", message)
        case .lowStorage: L10n.tr("notice.lowStorage")
        case let .failed(message): L10n.format("notice.failed", message)
        case let .saved(inPhotos): L10n.tr(inPhotos ? "notice.saved.photos" : "notice.saved.app")
        case let .photoSaved(inPhotos): L10n.tr(inPhotos ? "notice.photo.photos" : "notice.photo.app")
        case .photoFailed: L10n.tr("notice.photo.failed")
        case .noFormat: L10n.tr("notice.noFormat")
        }
        // What ended a recording or failed must not be missed: it stays longer and is felt.
        let isProblem = switch notice {
        case .stopped, .failed, .photoFailed, .thermalShutdown, .noFormat: true
        default: false
        }
        if isProblem {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        display(text, seconds: isProblem ? 10 : 4)
    }

    private func display(_ text: String, seconds: Int) {
        noticeLabel.text = text
        noticeTask?.cancel()
        UIView.animate(withDuration: 0.2) { self.noticeLabel.alpha = 1 }
        UIAccessibility.post(notification: .announcement, argument: text)
        // A UI test reads the notice by polling, which can take longer than the notice stays.
        guard !AppEnvironment.isUITest else { return }
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            UIView.animate(withDuration: 0.4) { self.noticeLabel.alpha = 0 }
        }
    }

    private func showHintIfNeeded() {
        guard !AppEnvironment.isUITest, snapshot.isReady, snapshot.mode == .dual, deniedView == nil,
              noticeLabel.alpha == 0, !UserDefaults.standard.bool(forKey: Self.hintShownKey)
        else { return }
        UserDefaults.standard.set(true, forKey: Self.hintShownKey)
        display(L10n.tr("capture.hint"), seconds: 8)
    }

    @objc private func dismissNotice() {
        noticeTask?.cancel()
        UIView.animate(withDuration: 0.2) { self.noticeLabel.alpha = 0 }
    }

    // MARK: Permissions

    private func requestAccessAndStart() {
        if AppEnvironment.usesSyntheticCamera {
            engine.start()
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            requestMicrophoneThenStart()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor [weak self] in
                    if granted {
                        self?.requestMicrophoneThenStart()
                    } else {
                        self?.showDenied()
                    }
                }
            }
        default:
            showDenied()
        }
    }

    private func requestMicrophoneThenStart() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                Task { @MainActor [weak self] in self?.engine.start() }
            }
        } else {
            engine.start()
        }
    }

    private func showDenied() {
        guard deniedView == nil else { return }
        let container = UIView()
        container.backgroundColor = .black
        container.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.text = L10n.tr("permission.camera.denied")
        label.textColor = .white
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .body)
        var configuration = UIButton.Configuration.filled()
        configuration.title = L10n.tr("permission.openSettings")
        let button = UIButton(configuration: configuration)
        button.accessibilityIdentifier = "permission.openSettings"
        button.addTarget(self, action: #selector(openSystemSettings), for: .touchUpInside)
        var libraryConfiguration = UIButton.Configuration.tinted()
        libraryConfiguration.title = L10n.tr("capture.library")
        let library = UIButton(configuration: libraryConfiguration)
        library.accessibilityIdentifier = "permission.library"
        library.addTarget(self, action: #selector(openLibrary), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [label, button, library])
        stack.axis = .vertical
        stack.spacing = 20
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        view.addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: view.topAnchor),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -32),
        ])
        deniedView = container
    }

    @objc private func recheckAccess() {
        // Coming back to the foreground restarts the cameras.
        if let cover = sleepView {
            cover.removeFromSuperview()
            sleepView = nil
        }
        restartSleepTimer()
        guard let denied = deniedView, AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        denied.removeFromSuperview()
        deniedView = nil
        requestMicrophoneThenStart()
    }

    @objc private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: Actions

    @objc private func toggleRecording() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if snapshot.isRecording {
            engine.stopRecording()
        } else {
            engine.startRecording()
        }
    }

    @objc private func takePhoto() {
        engine.capturePhoto()
        UIView.animate(withDuration: 0.08, animations: { self.previewView.alpha = 0.3 }, completion: { _ in
            UIView.animate(withDuration: 0.15) { self.previewView.alpha = 1 }
        })
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !openedLaunchScreen else { return }
        openedLaunchScreen = true
        if AppEnvironment.value(after: "-screen") == "settings" {
            openSettings()
        }
    }

    private var openedLaunchScreen = false

    @objc private func openSettings() {
        let navigation = UINavigationController(rootViewController: SettingsViewController(engine: engine))
        present(navigation, animated: true)
    }

    @objc private func layoutButtonTapped() {
        presentLayouts()
    }

    @objc private func swapButtonTapped() {
        handleDoubleTap()
    }

    @objc private func openLibrary() {
        let navigation = CoveringNavigationController(rootViewController: LibraryViewController())
        // Nothing to hold without camera access: the cameras were never started.
        if deniedView == nil {
            // Watching or exporting a recording needs no cameras: they only heat the phone.
            navigation.onCover = { [weak self] in self?.engine.hold() }
            navigation.onUncover = { [weak self] in
                self?.engine.release()
                self?.restartSleepTimer()
            }
        }
        present(navigation, animated: true)
    }

    // MARK: Gestures

    private var mapping: ViewMapping {
        ViewMapping(
            viewWidth: Double(previewView.bounds.width),
            viewHeight: Double(previewView.bounds.height),
            canvas: snapshot.canvas,
            quarterTurns: snapshot.orientation.displayTurns
        )
    }

    private func canvasPoint(_ recognizer: UIGestureRecognizer) -> LayoutPoint {
        let location = recognizer.location(in: previewView)
        let size = previewView.bounds.size
        guard size.width > 0, size.height > 0 else { return .center }
        return mapping.canvasPoint(view: LayoutPoint(
            x: Double(location.x / size.width),
            y: Double(location.y / size.height)
        ))
    }

    /// The badge and the controls are fixed to the portrait view; the canvas is turned by `quarterTurns`
    /// (`ViewMapping.canvasPoint(display:)`), so each view edge lands on a different canvas edge.
    private var snapInsets: LayoutInsets {
        let mapping = mapping
        let rect = mapping.displayRect
        let height = Double(previewView.bounds.height)
        guard height > 0, rect.height > 0 else { return .zero }
        let top = Double(badgeContainer.frame.maxY) / height
        let bottom = Double(previewView.bounds.height - controls.frame.minY) / height
        let viewTop = max(0, (top - rect.y) / rect.height)
        let viewBottom = max(0, (bottom - rect.y) / rect.height)
        switch mapping.quarterTurns {
        case 1: return LayoutInsets(left: viewTop, right: viewBottom)
        case 2: return LayoutInsets(top: viewBottom, bottom: viewTop)
        case 3: return LayoutInsets(left: viewBottom, right: viewTop)
        default: return LayoutInsets(top: viewTop, bottom: viewBottom)
        }
    }

    /// Source aspect of a camera as the compositor sees it: the buffer aspect after the quarter turns.
    private func sourceAspect(for camera: CameraPosition) -> Double? {
        guard let pair = snapshot.active?.pair else { return nil }
        // One camera shown twice has only that camera's format.
        guard let format = pair.format(for: snapshot.shownTwice ?? camera), format.width > 0, format.height > 0
        else {
            return nil
        }
        let aspect = Double(format.width) / Double(format.height)
        let turns = ((snapshot.orientation.turns(for: camera) % 4) + 4) % 4
        return turns % 2 == 0 ? aspect : 1 / aspect
    }

    private func isMirrored(_ camera: CameraPosition) -> Bool {
        guard SettingsStore.shared.settings.mirrorFront else { return false }
        return snapshot.shownTwice == .front || (camera == .front && snapshot.second.isMirrored)
    }

    private func update(_ change: (inout LayoutState) -> Void) {
        var layout = engine.layout
        change(&layout)
        engine.layout = layout
        updatePreviewValue()
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(storeLayout), object: nil)
        perform(#selector(storeLayout), with: nil, afterDelay: 0.5)
    }

    @objc private func storeLayout() {
        let layout = engine.layout
        guard !layout.isSingle else { return }
        SettingsStore.shared.layout = layout.upright(snapshot.canvas)
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard snapshot.mode == .dual else { return }
        let layout = engine.layout
        switch recognizer.state {
        case .began:
            let point = canvasPoint(recognizer)
            if let pip = layout.pipIndex, layout.panes[pip].frame.contains(point) {
                drag = isChoosingSection ? .crop(pip) : .pip
            } else if layout.isNearDivider(point) {
                drag = .divider
            } else if let index = layout.paneIndex(at: point) {
                drag = .crop(index)
            } else {
                drag = nil
            }
        case .changed:
            let translation = recognizer.translation(in: previewView)
            recognizer.setTranslation(.zero, in: previewView)
            let size = previewView.bounds.size
            guard size.width > 0, size.height > 0, let drag else { return }
            let delta = mapping.canvasDelta(view: LayoutPoint(
                x: Double(translation.x / size.width),
                y: Double(translation.y / size.height)
            ))
            let point = canvasPoint(recognizer)
            let canvasAspect = snapshot.canvas.aspect
            update { layout in
                switch drag {
                case .pip:
                    layout.movePiP(by: delta)
                case .divider:
                    layout.setDivider(layout.preset == .sideBySide ? point.x : point.y)
                case let .crop(index):
                    guard layout.panes.indices.contains(index) else { return }
                    let camera = layout.panes[index].camera
                    guard let aspect = sourceAspect(for: camera) else { return }
                    layout.slideCrop(
                        paneAt: index,
                        by: delta,
                        canvasAspect: canvasAspect,
                        sourceAspect: aspect,
                        mirrored: isMirrored(camera)
                    )
                }
            }
        case .ended, .cancelled, .failed:
            if case .pip? = drag {
                let insets = snapInsets
                let aspect = snapshot.canvas.aspect
                let distance = LayoutLimits.pipAttachDistance
                update { $0.snapPiP(canvasAspect: aspect, insets: insets, within: distance) }
            }
            drag = nil
        default:
            break
        }
    }

    /// Two touches that are clearly side by side change the width, clearly above each other the height.
    private func axis(of recognizer: UIPinchGestureRecognizer) -> PinchAxis {
        guard recognizer.numberOfTouches >= 2 else { return .uniform }
        let first = recognizer.location(ofTouch: 0, in: previewView)
        let second = recognizer.location(ofTouch: 1, in: previewView)
        let dx = abs(first.x - second.x)
        let dy = abs(first.y - second.y)
        if dx > dy * Self.pinchAxisRatio { return .horizontal }
        if dy > dx * Self.pinchAxisRatio { return .vertical }
        return .uniform
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        guard snapshot.mode == .dual else { return }
        switch recognizer.state {
        case .began:
            pinchAxis = axis(of: recognizer)
            pinchedPiP = false
        case .changed:
            let scale = Double(recognizer.scale)
            recognizer.scale = 1
            let point = canvasPoint(recognizer)
            let aspect = snapshot.canvas.aspect
            // The canvas is turned against the view by an odd number of quarter turns: its axes swap.
            let turned = mapping.quarterTurns % 2 == 1
            let viewAxis = pinchAxis
            let zoomsPiP = isChoosingSection
            var resizedPiP = false
            update { layout in
                // Two fingers rarely fit into the small picture: a pinch next to it counts as well.
                if let pip = layout.pipIndex, layout.panes[pip].frame.contains(point, margin: 0.08) {
                    guard !zoomsPiP else {
                        layout.zoomCrop(paneAt: pip, scale: scale)
                        return
                    }
                    resizedPiP = true
                    switch viewAxis {
                    case .uniform:
                        layout.resizePiP(scale: scale)
                    case .horizontal:
                        layout.reshapePiP(
                            scaleX: turned ? 1 : scale,
                            scaleY: turned ? scale : 1,
                            canvasAspect: aspect
                        )
                    case .vertical:
                        layout.reshapePiP(
                            scaleX: turned ? scale : 1,
                            scaleY: turned ? 1 : scale,
                            canvasAspect: aspect
                        )
                    }
                } else if let index = layout.paneIndex(at: point) {
                    layout.zoomCrop(paneAt: index, scale: scale)
                }
            }
            if resizedPiP {
                pinchedPiP = true
            }
        case .ended, .cancelled, .failed:
            if pinchedPiP {
                let insets = snapInsets
                let aspect = snapshot.canvas.aspect
                update { $0.settlePiP(canvasAspect: aspect, insets: insets) }
            }
            pinchedPiP = false
        default:
            break
        }
    }

    /// A tap on the small picture starts choosing its section, the next one anywhere ends it.
    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard snapshot.mode == .dual, snapshot.isReady else { return }
        if isChoosingSection {
            setChoosingSection(false)
        } else if let pip = engine.layout.pipIndex,
                  engine.layout.panes[pip].frame.contains(canvasPoint(recognizer))
        {
            setChoosingSection(true)
        }
    }

    @objc private func handleDoubleTap() {
        if snapshot.mode == .dual, snapshot.shownTwice == nil {
            update { $0.swap() }
        } else if snapshot.mode == .dual {
            guard !snapshot.isRecording, !snapshot.isStarting else { return }
            SettingsStore.shared.update { $0.sameCamera = $0.sameCamera.other }
        } else if !snapshot.isRecording {
            SettingsStore.shared.update { $0.singleCamera = $0.singleCamera.other }
        }
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        presentLayouts()
    }

    private func presentLayouts() {
        guard snapshot.mode == .dual else { return }
        let sheet = UIAlertController(
            title: L10n.tr("capture.layout.title"),
            message: nil,
            preferredStyle: .actionSheet
        )
        let presets: [(LayoutPreset, String)] = [
            (.pip, "capture.layout.pip"),
            (.sideBySide, "capture.layout.sideBySide"),
            (.topBottom, "capture.layout.topBottom"),
        ]
        let aspect = snapshot.canvas.aspect
        let style = SettingsStore.shared.settings.pipStyle
        for (preset, key) in presets {
            let action = UIAlertAction(title: L10n.tr(key), style: .default) { [weak self] _ in
                self?.update {
                    $0.apply(preset, canvasAspect: aspect)
                    $0.setPiPStyle(style)
                }
            }
            action.accessibilityIdentifier = "layout.\(preset.rawValue)"
            sheet.addAction(action)
        }
        let insets = snapInsets
        let shapes: [(String, String, Double)] = [
            ("capture.layout.pipVertical", "layout.pipVertical", LayoutLimits.pipVerticalAspect),
            ("capture.layout.pipSquare", "layout.pipSquare", LayoutLimits.pipSquareAspect),
            ("capture.layout.pipHorizontal", "layout.pipHorizontal", LayoutLimits.pipHorizontalAspect),
        ]
        for (key, identifier, shape) in shapes {
            let action = UIAlertAction(title: L10n.tr(key), style: .default) { [weak self] _ in
                // Only the shape changes: the small picture keeps its place and its size.
                self?.update { layout in
                    if layout.preset != .pip {
                        layout.apply(.pip, canvasAspect: aspect)
                        layout.setPiPStyle(style)
                        layout.snapPiP(canvasAspect: aspect, insets: insets)
                    }
                    layout.setPiPAspect(shape, canvasAspect: aspect)
                    layout.snapPiP(canvasAspect: aspect, insets: insets, within: LayoutLimits.pipAttachDistance)
                }
            }
            action.accessibilityIdentifier = identifier
            sheet.addAction(action)
        }
        sheet.addAction(UIAlertAction(title: L10n.tr("common.cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = previewView
        present(sheet, animated: true)
    }
}

/// Tells when it covers the camera screen and when it starts to go away. A swipe down that is let go again covers
/// it once more.
final class CoveringNavigationController: UINavigationController {
    var onCover: (() -> Void)?
    var onUncover: (() -> Void)?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        onCover?()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed {
            onUncover?()
        }
    }
}

/// A label with room around its text and fully round ends.
final class ChipLabel: UILabel {
    private let insets = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        preferredMaxLayoutWidth = bounds.width - insets.left - insets.right
        layer.cornerCurve = .continuous
        layer.cornerRadius = min(bounds.height / 2, 18)
    }
}

/// Sees every touch on the view without taking it from anything.
final class TouchObserver: UIGestureRecognizer {
    private let touched: () -> Void

    init(_ touched: @escaping () -> Void) {
        self.touched = touched
        super.init(target: nil, action: nil)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        touched()
        state = .failed
    }
}

private final class HandleView: UIImageView {
    override func point(inside point: CGPoint, with _: UIEvent?) -> Bool {
        bounds.insetBy(dx: -10, dy: -10).contains(point)
    }
}
