@preconcurrency import AVFoundation
import AVKit
import CoreMotion
import JanusKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

final class CaptureViewController: UIViewController {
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
    private let exposureButton = UIButton(type: .system)
    private let exposurePanel = ExposurePanel()
    private let reticle = FocusReticle()
    private let lockButton = LockButton()
    private var shownBias: Double?
    private let zoomPill = ZoomPill()
    private var zoomPillCentre: NSLayoutConstraint?
    /// Keeps the pill off the place where the small picture starts out.
    private var zoomPillLimit: NSLayoutConstraint?
    /// The camera of the large picture the running pinch began on; nil while it resizes or crops the small one.
    private var pinchedCamera: CameraPosition?
    /// Crop zooms of pictures that are large for now: they apply again once their picture is small.
    private var parkedCrops: [CameraPosition: Double] = [:]
    /// The running drag moves the sun beside the tapped place, not a picture.
    private var setsExposure = false
    private var deniedView: UIView?
    private var sleepView: UIView?
    private var sleepTask: Task<Void, Never>?
    private var powerTask: Task<Void, Never>?

    private let torchButton = UIButton(type: .system)
    private let selfTimerButton = UIButton(type: .system)
    private var topRowCenter: NSLayoutConstraint?
    private let countdownButton = CountdownButton()
    private var countdown = Countdown()
    private var countdownTask: Task<Void, Never>?
    private let gridOverlay = GridOverlay()
    private let levelOverlay = LevelOverlay()
    private var levelMeter = LevelMeter()
    private let motion = CMMotionManager()
    private var captureButtons: AVCaptureEventInteraction?
    private var isChoosingLayout = false
    /// Settings or the library lie over the camera screen.
    private var isCovered = false
    private var isInBackground = false
    private var playsHaptics = false

    private var snapshot = EngineSnapshot()
    private var drag: LayoutDrag?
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
    private static let exposureHintShownKey = "hint.exposure.shown"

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
        buildZoomPill()
        buildTopButtons()
        buildViewfinder()
        buildCaptureButtons()
        buildGestures()
        allowHaptics(true)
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
        // iOS shows a permission dialog only to an active app: location is asked for again then.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(updateViewfinder),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(leftForeground),
            name: UIApplication.didEnterBackgroundNotification,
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
        guard !snapshot.isRecording, !snapshot.isStarting, !countdown.isRunning, snapshot.isReady,
              presentedViewController == nil
        else {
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
        updateViewfinder()
    }

    @objc private func wake() {
        guard let cover = sleepView else { return }
        cover.removeFromSuperview()
        sleepView = nil
        engine.resume()
        restartSleepTimer()
        updateViewfinder()
    }

    // MARK: Views

    private func buildPreview() {
        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewView.isAccessibilityElement = true
        previewView.accessibilityIdentifier = "capture.preview"
        if AppEnvironment.isUITest {
            previewView.valueProvider = { [weak self] in self?.layoutValue ?? "" }
        } else {
            // VoiceOver cannot double-tap or hold the preview: the same actions by name.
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
                UIAccessibilityCustomAction(name: L10n.tr("capture.exposure.lock")) { [weak self] _ in
                    self?.lockMainPicture() ?? false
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
        reticle.isHidden = true
        reticle.accessibilityIdentifier = "capture.focus"
        // VoiceOver has the dial: a place in the picture cannot be found by ear.
        reticle.isAccessibilityElement = AppEnvironment.isUITest
        view.insertSubview(reticle, aboveSubview: previewView)
    }

    private func buildSectionControls() {
        sectionOutline.isUserInteractionEnabled = false
        sectionOutline.layer.borderWidth = 2
        sectionOutline.layer.borderColor = UIColor.systemYellow.cgColor
        sectionOutline.isHidden = true
        view.insertSubview(sectionOutline, aboveSubview: previewView)
        sectionBar.isHidden = true
        sectionBar.onSelect = { [weak self] position in self?.showSection(position) }
        sectionBar.onFollow = { [weak self] in self?.update { $0.setFollowsFace(!$0.followsFace) } }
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
        let shown = shownLayout
        update {
            $0.takeSection(paneAt: index, from: shown)
            $0.setCropSection(
                position,
                paneAt: index,
                canvasAspect: canvasAspect,
                sourceAspect: aspect,
                mirrored: mirrored
            )
        }
    }

    /// The layout as the preview draws it: with the section of a picture that follows a face.
    private var shownLayout: LayoutState {
        let layout = engine.layout
        guard let index = layout.followingPane, let aspect = sourceAspect(for: layout.panes[index].camera)
        else { return layout }
        return layout.following(engine.faceAim, canvasAspect: snapshot.canvas.aspect, sourceAspect: aspect)
    }

    /// The outline lies on the small picture, the buttons beside it on the side with more room.
    private func layoutSectionControls() {
        let layout = shownLayout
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
        sectionBar.show(axis: axis, quarterTurns: mapping.quarterTurns, follows: layout.followsFace)
        let half = SectionBar.size.height / 2
        let above = frame.minY - 12 - half
        let below = frame.maxY + 12 + half
        let top = topRowBottom + 12 + half
        let bottom = (exposurePanel.isHidden ? sideControls : exposurePanel).frame.minY - 12 - half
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
        layoutTopRow()
        layoutPiPHandle()
        layoutSectionControls()
        layoutReticle()
        layoutGrid()
    }

    /// The row of the badge lies inside the picture, or below the sensor housing where the picture begins above it.
    private func layoutTopRow() {
        let picture = CGFloat(mapping.displayRect.y) * previewView.bounds.height
        let center = max(view.safeAreaInsets.top + 4, picture + 6) + 22
        if topRowCenter?.constant != center {
            topRowCenter?.constant = center
        }
    }

    private var topRowBottom: CGFloat {
        max(badgeContainer.frame.maxY, selfTimerButton.frame.maxY)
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
        badge.adjustsFontSizeToFitWidth = true
        badge.minimumScaleFactor = 0.7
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
        lockButton.isHidden = true
        lockButton.addTarget(self, action: #selector(unlock), for: .touchUpInside)
        let status = StatusStack(arrangedSubviews: [timerLabel, lockButton])
        status.axis = .vertical
        status.alignment = .center
        status.spacing = 8
        status.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(status)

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
        let topRow = badgeContainer.centerYAnchor.constraint(equalTo: view.topAnchor, constant: 30)
        topRowCenter = topRow
        NSLayoutConstraint.activate([
            topRow,
            badgeContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            badge.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 5),
            badge.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -5),
            badge.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 10),
            badge.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -10),
            status.topAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: 8),
            status.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            // The notice keeps its place when a recording starts.
            status.heightAnchor.constraint(greaterThanOrEqualToConstant: 26),
            timerLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
            timerLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 26),
            noticeLabel.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 8),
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
        photoButton.addTarget(self, action: #selector(photoPressed), for: .touchUpInside)
        shutter.addTarget(self, action: #selector(shutterPressed), for: .touchUpInside)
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
        buildExposureButton()
        sideControls.axis = .horizontal
        sideControls.spacing = 12
        sideControls.alignment = .center
        sideControls.translatesAutoresizingMaskIntoConstraints = false
        sideControls.addArrangedSubview(layoutButton)
        sideControls.addArrangedSubview(exposureButton)
        view.addSubview(sideControls)
        exposurePanel.isHidden = true
        exposurePanel.onChange = { [weak self] bias in
            self?.engine.updateExposure { $0.setBias(bias) }
            self?.updateExposureButton()
        }
        exposurePanel.onClose = { [weak self] in self?.showExposurePanel(false) }
        exposurePanel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(exposurePanel)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            exposurePanel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            exposurePanel.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            exposurePanel.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -12),
            sideControls.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            sideControls.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -16),
        ])
    }

    private func buildExposureButton() {
        func style(_ font: UIFont) -> UIConfigurationTextAttributesTransformer {
            UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = font
                return attributes
            }
        }
        var configuration = UIButton.Configuration.glass()
        configuration.subtitle = L10n.tr("capture.exposure.unit")
        configuration.titleTextAttributesTransformer = style(.monospacedDigitSystemFont(ofSize: 14, weight: .semibold))
        configuration.subtitleTextAttributesTransformer = style(.systemFont(ofSize: 9, weight: .medium))
        configuration.titleAlignment = .center
        configuration.titlePadding = 0
        configuration.titleLineBreakMode = .byClipping
        configuration.contentInsets = .zero
        configuration.cornerStyle = .capsule
        exposureButton.configuration = configuration
        exposureButton.accessibilityIdentifier = "capture.exposure"
        exposureButton.accessibilityLabel = L10n.tr("capture.exposure")
        exposureButton.widthAnchor.constraint(equalToConstant: 48).isActive = true
        exposureButton.heightAnchor.constraint(equalToConstant: 48).isActive = true
        exposureButton.addTarget(self, action: #selector(openExposure), for: .touchUpInside)
        updateExposureButton()
    }

    private func updateExposureButton() {
        let bias = engine.exposure.bias
        guard bias != shownBias else { return }
        shownBias = bias
        let text = ExposureText.stops(bias)
        exposureButton.accessibilityValue = text
        exposureButton.configuration?.title = text
        exposureButton.configuration?.colorGlass(bias == 0 ? nil : .systemYellow)
    }

    @objc private func openExposure() {
        showExposurePanel(true)
    }

    /// The panel takes the place of the buttons above the shutter; everything below stays in reach.
    private func showExposurePanel(_ shows: Bool) {
        exposurePanel.show(engine.exposure.bias)
        exposurePanel.isHidden = !shows
        sideControls.isHidden = shows
        layoutSectionControls()
        updateZoom()
        UIAccessibility.post(
            notification: .layoutChanged,
            argument: shows ? exposurePanel.focusElement : exposureButton
        )
    }

    // MARK: Zoom

    private func buildZoomPill() {
        zoomPill.translatesAutoresizingMaskIntoConstraints = false
        zoomPill.isHidden = true
        zoomPill.onSelect = { [weak self] factor in
            guard let self else { return }
            setZoom(factor, of: engine.layout.primary, settles: true, ramps: true)
        }
        zoomPill.onScale = { [weak self] scale, settles in
            guard let self else { return }
            let slot = engine.layout.primary
            guard let factor = zoom(of: slot)?.factor else { return }
            setZoom(factor * scale, of: slot, settles: settles)
        }
        view.addSubview(zoomPill)
        // Above the shutter, clear of the buttons beside it; its items narrow where there is not enough room.
        let center = zoomPill.centerXAnchor.constraint(equalTo: shutter.centerXAnchor)
        center.priority = .defaultLow
        zoomPillCentre = center
        let beforeSmallPicture = NSLayoutConstraint(
            item: zoomPill,
            attribute: .trailing,
            relatedBy: .lessThanOrEqual,
            toItem: view,
            attribute: .trailing,
            multiplier: 1 - LayoutLimits.pipMargin - LayoutLimits.pipDefaultSize,
            constant: -8
        )
        // The gap gives way on a screen too narrow for the smallest items.
        beforeSmallPicture.priority = UILayoutPriority(999)
        zoomPillLimit = beforeSmallPicture
        NSLayoutConstraint.activate([
            center,
            zoomPill.leadingAnchor.constraint(greaterThanOrEqualTo: sideControls.trailingAnchor, constant: 4),
            zoomPill.centerYAnchor.constraint(equalTo: sideControls.centerYAnchor),
        ])
    }

    /// A video keeps the lens it runs on, from the start of its countdown. A photo waits for a lens change.
    private var maySwitchLens: Bool {
        !snapshot.isRecording && !snapshot.isStarting && countdown.shot != .video
    }

    /// The zoom of the picture in a slot. One camera shown twice zooms by the crop of the picture.
    private func zoom(of slot: CameraPosition) -> Zoom? {
        guard let info = snapshot.zoom[slot] else { return nil }
        guard info.isShownTwice else {
            let digital = SettingsStore.shared.settings.digitalZoom
            return engine.zoomControl.zoom(for: info, maySwitch: maySwitchLens, digital: digital)
        }
        let layout = engine.layout
        return layout.paneIndex(for: slot).map { index in
            ZoomPolicy.zoom(layout.panes[index].cropZoom, info: info, maySwitch: true)
        }
    }

    private func setZoom(_ factor: Double, of slot: CameraPosition, settles: Bool, ramps: Bool = false) {
        guard snapshot.shownTwice == nil else {
            guard let index = engine.layout.paneIndex(for: slot) else { return }
            update { layout in
                layout.zoomCrop(paneAt: index, scale: factor / layout.panes[index].cropZoom)
            }
            return
        }
        // A step of VoiceOver must not reach past the lens of a video, see `maySwitchLens`.
        var factor = factor
        if !maySwitchLens, let info = snapshot.zoom[slot] {
            factor = ZoomPolicy.zoom(factor, info: info, maySwitch: false).factor
        }
        engine.setZoom(factor, of: slot, settles: settles, ramps: ramps)
        updateZoom()
        layoutReticle()
    }

    /// The pill is about the large picture, the first one where both are that large; during a pinch about the one
    /// under the fingers.
    private func updateZoom() {
        // With a small picture the pill moves aside for it; without one the middle counts for more than the width
        // of the items.
        let hasSmallPicture = engine.layout.pipIndex != nil
        zoomPillLimit?.isActive = hasSmallPicture
        zoomPillCentre?.priority = hasSmallPicture ? .defaultLow : UILayoutPriority(751)
        guard snapshot.isReady, exposurePanel.isHidden,
              let shown = zoom(of: pinchedCamera ?? engine.layout.primary),
              shown.items.count > 1
        else {
            zoomPill.isHidden = true
            return
        }
        zoomPill.isHidden = false
        zoomPill.show(shown)
    }

    // MARK: Torch and self-timer

    private func buildTopButtons() {
        configure(
            torchButton,
            symbol: "flashlight.off.fill",
            size: 44,
            identifier: "capture.torch",
            label: L10n.tr("capture.torch")
        )
        torchButton.addTarget(self, action: #selector(toggleTorch), for: .touchUpInside)
        configure(
            selfTimerButton,
            symbol: "timer",
            size: 44,
            identifier: "capture.selfTimer",
            label: L10n.tr("capture.selfTimer")
        )
        selfTimerButton.configuration?.imagePlacement = .top
        selfTimerButton.configuration?.contentInsets = .zero
        selfTimerButton.configuration?.titleLineBreakMode = .byClipping
        selfTimerButton.configuration?.titleTextAttributesTransformer =
            UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
                return attributes
            }
        selfTimerButton.showsMenuAsPrimaryAction = true
        updateSelfTimerButton()
        let guide = view.safeAreaLayoutGuide
        for button in [torchButton, selfTimerButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(button)
            button.centerYAnchor.constraint(equalTo: badgeContainer.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            torchButton.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            selfTimerButton.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            badgeContainer.leadingAnchor.constraint(greaterThanOrEqualTo: torchButton.trailingAnchor, constant: 8),
            badgeContainer.trailingAnchor.constraint(lessThanOrEqualTo: selfTimerButton.leadingAnchor, constant: -8),
        ])
        updateTorchButton()
    }

    private func updateTorchButton() {
        let torch = snapshot.torch
        let isOn = torch == .on
        torchButton.isHidden = torch == .absent
        torchButton.isEnabled = snapshot.isReady && torch != .unavailable
        torchButton.configuration?.image = UIImage(
            systemName: isOn ? "flashlight.on.fill" : "flashlight.off.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 44 * 0.4, weight: .medium)
        )
        torchButton.configuration?.colorGlass(isOn ? .systemYellow : nil)
        torchButton.accessibilityValue = L10n.tr(isOn ? "capture.torch.on" : "capture.torch.off")
    }

    @objc private func toggleTorch() {
        engine.setTorch(snapshot.torch != .on)
    }

    /// Off shows the timer alone, a set one its seconds in yellow.
    private func updateSelfTimerButton() {
        let settings = SettingsStore.shared.settings
        let selected = settings.selfTimer
        func title(of timer: SelfTimer) -> String {
            timer == .off
                ? L10n.tr("capture.selfTimer.off")
                : L10n.format("capture.selfTimer.seconds", timer.seconds)
        }
        let waits = settings.selfTimerChoices.map { timer in
            UIAction(title: title(of: timer), state: timer == selected ? .on : .off) { [weak self] _ in
                self?.chooseSelfTimer(timer)
            }
        }
        let custom = UIAction(title: L10n.tr("capture.selfTimer.custom")) { [weak self] _ in
            self?.presentSelfTimerWheel()
        }
        custom.accessibilityIdentifier = "capture.selfTimer.custom"
        // Only the waits carry the checkmark: the line that opens the wheel is never the choice itself.
        selfTimerButton.menu = UIMenu(
            title: L10n.tr("capture.selfTimer"),
            children: [UIMenu(options: [.displayInline, .singleSelection], children: waits), custom]
        )
        let isOff = selected == .off
        selfTimerButton.configuration?.image = UIImage(
            systemName: "timer",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: isOff ? 44 * 0.4 : 13, weight: .medium)
        )
        selfTimerButton.configuration?.title = isOff ? nil : title(of: selected)
        selfTimerButton.configuration?.colorGlass(isOff ? nil : .systemYellow)
        selfTimerButton.accessibilityValue = isOff ? title(of: selected) : selected.spoken
    }

    private func chooseSelfTimer(_ timer: SelfTimer) {
        SettingsStore.shared.update { $0.selfTimer = timer }
        updateSelfTimerButton()
    }

    private func presentSelfTimerWheel() {
        guard !snapshot.isRecording, !snapshot.isStarting else { return }
        let start = SettingsStore.shared.settings.selfTimerWheelStart
        let sheet = SelfTimerViewController(start: start) { [weak self] timer in
            self?.chooseSelfTimer(timer)
        }
        let navigation = CoveringNavigationController(rootViewController: sheet)
        navigation.sheetPresentationController?.detents = [.custom { min(300, $0.maximumDetentValue) }]
        navigation.onCover = { [weak self] in self?.cover(true) }
        navigation.onUncover = { [weak self] in self?.cover(false) }
        cover(true)
        present(navigation, animated: true)
    }

    @objc private func shutterPressed() {
        press(.video)
    }

    @objc private func photoPressed() {
        press(.photo)
    }

    private func press(_ shot: Shot) {
        let step = countdown.press(
            shot,
            timer: SettingsStore.shared.settings.selfTimer,
            isRecording: snapshot.isRecording
        )
        if case .count = step {
            countdownTask = Task { @MainActor [weak self] in
                while true {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self else { return }
                    let isRecording = snapshot.isRecording || snapshot.isStarting
                    guard let next = countdown.tick(isRecording: isRecording) else { return }
                    run(next)
                }
            }
        }
        run(step)
        keepAwake()
        updateCaptureLabels()
    }

    private func run(_ step: Countdown.Step) {
        switch step {
        case let .count(seconds):
            // The low-power preview switches formats first: in time for the video to begin when the wait is over, and
            // not for the whole of a long one.
            if countdown.shot == .video, seconds <= 5 {
                engine.prepareRecording()
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            countdownButton.show(seconds, turns: mapping.quarterTurns)
            if seconds <= 10 || seconds % 10 == 0 {
                UIAccessibility.post(notification: .announcement, argument: String(seconds))
            }
        case .takePhoto:
            endCountdown()
            takePhoto()
        case .startRecording:
            endCountdown()
            startRecording()
        case .stopRecording:
            endCountdown()
            stopRecording()
        case .cancel:
            endCountdown()
            engine.cancelPreparedRecording()
        }
    }

    private func endCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownButton.isHidden = true
        keepAwake()
        updateCaptureLabels()
    }

    /// Neither a recording nor a wait of the self-timer, both left untouched, may end because the screen locks.
    private func keepAwake() {
        UIApplication.shared.isIdleTimerDisabled = snapshot.isRecording || countdown.isRunning
    }

    @objc private func cancelCountdown() {
        guard countdown.isRunning else { return }
        countdown.cancel()
        run(.cancel)
    }

    /// While the timer counts, either shot button ends the wait.
    private func updateCaptureLabels() {
        let cancels = countdown.isRunning ? L10n.tr("capture.selfTimer.cancel") : nil
        shutter.accessibilityLabel = cancels ?? L10n.tr(snapshot.isRecording ? "capture.stop" : "capture.record")
        photoButton.accessibilityLabel = cancels ?? L10n.tr("capture.photo")
        updateZoom()
    }

    // MARK: Viewfinder

    private func buildViewfinder() {
        gridOverlay.isHidden = true
        levelOverlay.isHidden = true
        // Lowest of what lies on the picture.
        view.insertSubview(gridOverlay, aboveSubview: previewView)
        view.insertSubview(levelOverlay, aboveSubview: gridOverlay)
        countdownButton.addTarget(self, action: #selector(cancelCountdown), for: .touchUpInside)
        view.addSubview(countdownButton)
        for overlay in [gridOverlay, levelOverlay, countdownButton] {
            overlay.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            gridOverlay.topAnchor.constraint(equalTo: previewView.topAnchor),
            gridOverlay.bottomAnchor.constraint(equalTo: previewView.bottomAnchor),
            gridOverlay.leadingAnchor.constraint(equalTo: previewView.leadingAnchor),
            gridOverlay.trailingAnchor.constraint(equalTo: previewView.trailingAnchor),
            levelOverlay.centerXAnchor.constraint(equalTo: previewView.centerXAnchor),
            levelOverlay.centerYAnchor.constraint(equalTo: previewView.centerYAnchor),
            levelOverlay.widthAnchor.constraint(equalToConstant: LevelOverlay.size.width),
            levelOverlay.heightAnchor.constraint(equalToConstant: LevelOverlay.size.height),
            countdownButton.centerXAnchor.constraint(equalTo: previewView.centerXAnchor),
            countdownButton.centerYAnchor.constraint(equalTo: previewView.centerYAnchor),
            countdownButton.widthAnchor.constraint(equalToConstant: CountdownButton.side),
            countdownButton.heightAnchor.constraint(equalToConstant: CountdownButton.side),
        ])
    }

    /// The volume buttons, the Camera Control and an Action button set to the camera all arrive here.
    private func buildCaptureButtons() {
        let interaction = AVCaptureEventInteraction(handler: { [weak self] event in
            if event.phase == .ended {
                self?.pressedCaptureButton()
            }
        })
        interaction.isEnabled = false
        view.addInteraction(interaction)
        captureButtons = interaction
    }

    /// Does what a tap on the matching button does, and nothing where that button cannot be tapped.
    private func pressedCaptureButton() {
        restartSleepTimer()
        let action = SettingsStore.shared.settings.volumeButtons
        let button = action == .photo ? photoButton : shutter
        guard takesCaptureButtons, button.isEnabled else { return }
        Diagnostics.shared.log("button", "hardware button: \(action.rawValue)")
        button.sendActions(for: .touchUpInside)
    }

    /// Otherwise they are the volume: with a screen over the cameras, and under the layouts unless they end a
    /// recording.
    private var takesCaptureButtons: Bool {
        SettingsStore.shared.settings.volumeButtons.captures(
            camerasRun: camerasRun,
            isChoosingLayout: isChoosingLayout,
            isRecording: snapshot.isRecording
        )
    }

    private var camerasRun: Bool {
        snapshot.isReady && sleepView == nil && deniedView == nil && !isCovered && !isInBackground
    }

    /// Grid, level, location, hardware buttons and a running self-timer all depend on the picture being there.
    @objc private func updateViewfinder() {
        let settings = SettingsStore.shared.settings
        captureButtons?.isEnabled = takesCaptureButtons
        if AppEnvironment.isUITest {
            // Nothing on the screen shows where the hardware buttons go: a test reads it here.
            layoutButton.accessibilityValue = takesCaptureButtons ? "on" : "off"
        }
        gridOverlay.isHidden = !settings.grid || !snapshot.isReady
        layoutGrid()
        showLevel(settings.level && camerasRun)
        // The place is only looked up while a capture is possible.
        engine.location?.setRunning(
            settings.location && sleepView == nil && deniedView == nil && !isCovered && !isInBackground
        )
        if !camerasRun {
            cancelCountdown()
        }
    }

    /// Thirds of the picture, left out where the small picture lies.
    private func layoutGrid() {
        guard !gridOverlay.isHidden else { return }
        let mapping = mapping
        let width = Double(previewView.bounds.width)
        let height = Double(previewView.bounds.height)
        func points(_ rect: LayoutRect) -> LayoutRect {
            LayoutRect(x: rect.x * width, y: rect.y * height, width: rect.width * width, height: rect.height * height)
        }
        let layout = engine.layout
        var hole: LayoutRect?
        var radius = 0.0
        if snapshot.mode == .dual, let index = layout.pipIndex {
            let pane = layout.panes[index]
            let shown = points(mapping.viewRect(canvas: pane.frame))
            hole = shown
            radius = pane.radius(width: shown.width, height: shown.height)
        }
        gridOverlay.show(ThirdsGrid.lines(in: points(mapping.displayRect), around: hole, radius: radius))
    }

    private func showLevel(_ shows: Bool) {
        guard shows else {
            guard !levelOverlay.isHidden else { return }
            motion.stopDeviceMotionUpdates()
            levelMeter = LevelMeter()
            levelOverlay.show(levelMeter)
            levelOverlay.isHidden = true
            return
        }
        levelOverlay.isHidden = false
        if let gravity = AppEnvironment.testGravity {
            updateLevel(x: gravity.x, y: gravity.y, z: gravity.z)
            return
        }
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 30
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let gravity = data?.gravity else { return }
            let (x, y, z) = (gravity.x, gravity.y, gravity.z)
            MainActor.assumeIsolated {
                self?.updateLevel(x: x, y: y, z: z)
            }
        }
    }

    private func updateLevel(x: Double, y: Double, z: Double) {
        // An update that was already under way when the level was switched off.
        guard !levelOverlay.isHidden else { return }
        if levelMeter.update(x: x, y: y, z: z) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            // Said, since the lines are no element that would lie over the picture. Not into a recording, over the
            // numbers of the self-timer or under the sheet.
            let isBusy = snapshot.isRecording || snapshot.isStarting || countdown.isRunning || isChoosingLayout
            if !isBusy, levelMeter.say(at: CACurrentMediaTime()) {
                UIAccessibility.post(notification: .announcement, argument: L10n.tr("capture.level.level"))
            }
        }
        levelOverlay.show(levelMeter)
    }

    private func cover(_ covered: Bool) {
        isCovered = covered
        updateViewfinder()
        // The settings decide which lenses a recording offers.
        updateZoom()
    }

    private func setChoosingLayout(_ choosing: Bool) {
        isChoosingLayout = choosing
        updateViewfinder()
    }

    @objc private func leftForeground() {
        isInBackground = true
        updateViewfinder()
    }

    /// iOS mutes haptics while the microphone is live. Outside a recording nothing can pick them up.
    private func allowHaptics(_ allowed: Bool) {
        guard allowed != playsHaptics else { return }
        playsHaptics = allowed
        try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(allowed)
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
        longPress.delegate = self
        for recognizer in [pan, pinch, tap, doubleTap, longPress] {
            previewView.addGestureRecognizer(recognizer)
        }
    }

    // MARK: State

    private func apply(_ snapshot: EngineSnapshot) {
        let wasRecording = self.snapshot.isRecording
        if snapshot.second != self.snapshot.second {
            // Other cameras: their pictures start over.
            parkedCrops = [:]
        }
        self.snapshot = snapshot
        allowHaptics(!snapshot.isRecording && !snapshot.isStarting)
        // A wait that was begun before the recording showed must not outlive it.
        if snapshot.isRecording || snapshot.isStarting {
            cancelCountdown()
        }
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
            updateCaptureLabels()
            selfTimerButton.isHidden = snapshot.isRecording
            keepAwake()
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
        exposureButton.isEnabled = snapshot.isReady
        updateExposureButton()
        updateTorchButton()
        selfTimerButton.isEnabled = !snapshot.isStarting
        // One camera at a time, shown once or twice: swapping changes the camera, not during a recording.
        let swapsPictures = snapshot.mode == .dual && snapshot.shownTwice == nil
        swapButton.isEnabled = swapsPictures || !snapshot.isRecording
        if snapshot.noticeID != lastNoticeID, let notice = snapshot.notice {
            lastNoticeID = snapshot.noticeID
            show(notice)
            switch notice {
            case .interrupted, .thermalShutdown, .failed, .noFormat: cancelCountdown()
            default: break
            }
        }
        updateViewfinder()
        updatePreviewValue()
        showHintIfNeeded()
    }

    private func updateTimer() {
        guard let start = snapshot.recordingStart else { return }
        let seconds = Int(Date().timeIntervalSince(start))
        timerLabel.text = String(format: "%02d:%02d", seconds / 60, seconds % 60)
        timerLabel.accessibilityValue = timerLabel.text
    }

    private func updatePreviewValue() {
        layoutSectionControls()
        layoutPiPHandle()
        layoutReticle()
        layoutGrid()
        updateZoom()
        guard !AppEnvironment.isUITest else { return }
        previewView.accessibilityValue = switch engine.layout.preset {
        case .pip: L10n.tr("capture.layout.pip")
        case .sideBySide: L10n.tr("capture.layout.sideBySide")
        case .topBottom: L10n.tr("capture.layout.topBottom")
        }
    }

    /// What UI tests read from the preview: every picture as it is drawn.
    private var layoutValue: String {
        let layout = shownLayout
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
        return ([layout.preset.rawValue, layout.primary.rawValue] + frames).joined(separator: "|")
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
        updateViewfinder()
    }

    @objc private func recheckAccess() {
        // Coming back to the foreground restarts the cameras.
        if let cover = sleepView {
            cover.removeFromSuperview()
            sleepView = nil
        }
        restartSleepTimer()
        isInBackground = false
        updateViewfinder()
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

    private func startRecording() {
        // The recording about to begin must not hear this.
        allowHaptics(false)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        engine.startRecording()
    }

    private func stopRecording() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        engine.stopRecording()
    }

    private func takePhoto() {
        engine.capturePhoto()
        UIView.animate(withDuration: 0.08, animations: { self.previewView.alpha = 0.3 }, completion: { _ in
            UIView.animate(withDuration: 0.15) { self.previewView.alpha = 1 }
        })
    }

    @objc private func openSettings() {
        let navigation = CoveringNavigationController(rootViewController: SettingsViewController(engine: engine))
        navigation.onCover = { [weak self] in self?.cover(true) }
        navigation.onUncover = { [weak self] in self?.cover(false) }
        cover(true)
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
        let holds = deniedView == nil
        // Watching or exporting a recording needs no cameras: they only heat the phone.
        navigation.onCover = { [weak self] in
            self?.cover(true)
            if holds {
                self?.engine.hold()
            }
        }
        navigation.onUncover = { [weak self] in
            if holds {
                self?.engine.release()
                self?.restartSleepTimer()
            }
            self?.cover(false)
        }
        cover(true)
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
        let top = Double(topRowBottom) / height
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

    /// Aspect of a camera's upright picture: the format's sides, standing or lying like the canvas.
    private func sourceAspect(for camera: CameraPosition) -> Double? {
        // One camera shown twice has only that camera's format.
        guard let format = snapshot.active?.pair?.format(for: snapshot.shownTwice ?? camera),
              format.width > 0, format.height > 0
        else {
            return nil
        }
        let long = Double(max(format.width, format.height))
        let short = Double(min(format.width, format.height))
        return snapshot.canvas.isPortrait ? short / long : long / short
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

    // MARK: Focus and exposure

    /// Where the tapped place shows on the canvas, nil when no pane shows it.
    private var spotPoint: LayoutPoint? {
        guard snapshot.isReady, let spot = engine.exposure.spot, let aspect = sourceAspect(for: spot.camera)
        else { return nil }
        return engine.layout.spotPoint(
            spot,
            canvasAspect: snapshot.canvas.aspect,
            sourceAspect: aspect,
            mirrored: isMirrored(spot.camera),
            turns: snapshot.orientation.turns(for: spot.camera)
        )
    }

    private func layoutReticle() {
        let isLocked = engine.exposure.spot?.isLocked == true
        if lockButton.isHidden == isLocked {
            lockButton.isHidden = !isLocked
        }
        guard let point = spotPoint, let spot = engine.exposure.spot else {
            reticle.isHidden = true
            return
        }
        let mapping = mapping
        let place = mapping.viewRect(canvas: LayoutRect(x: point.x, y: point.y, width: 0, height: 0))
        let area = previewView.frame
        let center = CGPoint(x: area.minX + place.x * area.width, y: area.minY + place.y * area.height)
        // Upright like the picture when the phone is held sideways, the sun on the side that has room for it.
        let turn = CGAffineTransform(rotationAngle: CGFloat(mapping.quarterTurns) * .pi / 2)
        let sun = CGPoint(x: FocusReticle.sunOffset + 16, y: 0).applying(turn)
        let hasRoom = area.contains(CGPoint(x: center.x + sun.x, y: center.y + sun.y))
        reticle.isHidden = false
        reticle.center = center
        reticle.transform = turn
        reticle.show(bias: spot.bias, sunOnLeft: !hasRoom)
    }

    @discardableResult
    private func focus(at point: LayoutPoint, locks: Bool = false) -> Bool {
        guard let index = engine.layout.paneIndex(at: point) else { return false }
        let pane = engine.layout.panes[index]
        guard let aspect = sourceAspect(for: pane.camera) else { return false }
        let place = pane.sensorPoint(
            canvas: point,
            canvasAspect: snapshot.canvas.aspect,
            sourceAspect: aspect,
            mirrored: isMirrored(pane.camera),
            turns: snapshot.orientation.turns(for: pane.camera)
        )
        engine.updateExposure { $0.tap(pane.camera, at: place, locks: locks) }
        layoutReticle()
        if locks {
            reticle.lock()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            UIAccessibility.post(notification: .announcement, argument: lockButton.accessibilityLabel)
            return true
        }
        reticle.appear()
        // A notice that is on the screen counts more: the hint waits for the next tap.
        guard noticeLabel.alpha == 0, !UserDefaults.standard.bool(forKey: Self.exposureHintShownKey),
              !AppEnvironment.isUITest
        else { return true }
        UserDefaults.standard.set(true, forKey: Self.exposureHintShownKey)
        display(L10n.tr("capture.exposure.hint"), seconds: 6)
        return true
    }

    @objc private func unlock() {
        engine.updateExposure { $0.clearSpot() }
        layoutReticle()
    }

    /// For VoiceOver: a place cannot be found by ear, so it is the middle of the large picture.
    private func lockMainPicture() -> Bool {
        let layout = engine.layout
        guard snapshot.isReady, let index = layout.panes.indices.first(where: { $0 != layout.pipIndex })
        else { return false }
        let frame = layout.panes[index].frame
        let middle = LayoutPoint(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
        return focus(at: middle, locks: true)
    }

    private func startsExposureDrag(_ recognizer: UIPanGestureRecognizer) -> Bool {
        let size = previewView.bounds.size
        guard !isChoosingSection, size.width > 0, size.height > 0,
              let spot = spotPoint, let camera = engine.exposure.spot?.camera, let aspect = sourceAspect(for: camera)
        else { return false }
        let velocity = recognizer.velocity(in: previewView)
        let direction = mapping.canvasDelta(view: LayoutPoint(
            x: Double(velocity.x / size.width),
            y: Double(velocity.y / size.height)
        ))
        let reach = mapping.canvasDelta(view: LayoutPoint(
            x: FocusReticle.reach / Double(size.width),
            y: FocusReticle.reach / Double(size.height)
        ))
        return engine.layout.dragSetsExposure(
            startingAt: canvasPoint(recognizer),
            moving: direction,
            spot: spot,
            reach: LayoutPoint(x: abs(reach.x), y: abs(reach.y)),
            canvasAspect: snapshot.canvas.aspect,
            sourceAspect: aspect
        )
    }

    private func dragExposure(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began: reticle.stayBright()
        case .ended, .cancelled, .failed: reticle.wake()
        default: break
        }
        guard recognizer.state == .changed else { return }
        let translation = recognizer.translation(in: previewView)
        recognizer.setTranslation(.zero, in: previewView)
        // Up as seen by whoever holds the phone, also sideways.
        let up: CGFloat = switch mapping.quarterTurns {
        case 1: translation.x
        case 2: translation.y
        case 3: -translation.x
        default: -translation.y
        }
        engine.updateExposure { $0.adjustSpot(by: Double(up) / FocusReticle.pointsPerStop) }
        layoutReticle()
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        if recognizer.state == .began {
            setsExposure = startsExposureDrag(recognizer)
        }
        if setsExposure {
            dragExposure(recognizer)
            return
        }
        guard snapshot.mode == .dual else { return }
        let layout = engine.layout
        switch recognizer.state {
        case .began:
            drag = layout.drag(startingAt: canvasPoint(recognizer), choosingSection: isChoosingSection)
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
            let shown = shownLayout
            update { layout in
                // A section dragged by hand starts from where the face had it.
                if case let .crop(index) = drag {
                    layout.takeSection(paneAt: index, from: shown)
                }
                layout.apply(
                    drag,
                    delta: delta,
                    at: point,
                    canvasAspect: canvasAspect,
                    sourceAspect: sourceAspect(for:),
                    mirrored: isMirrored
                )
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

    private func axis(of recognizer: UIPinchGestureRecognizer) -> PinchAxis {
        guard recognizer.numberOfTouches >= 2 else { return .uniform }
        let first = recognizer.location(ofTouch: 0, in: previewView)
        let second = recognizer.location(ofTouch: 1, in: previewView)
        return PinchAxis(dx: Double(first.x - second.x), dy: Double(first.y - second.y))
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            pinchAxis = axis(of: recognizer)
            pinchedPiP = false
            pinchedCamera = largePicture(at: canvasPoint(recognizer))
        case .changed:
            let scale = Double(recognizer.scale)
            recognizer.scale = 1
            // One camera shown twice has no zoom of its own for each picture: the pinched one is cropped.
            if let camera = pinchedCamera, snapshot.shownTwice == nil {
                if let factor = zoom(of: camera)?.factor {
                    setZoom(factor * scale, of: camera, settles: false)
                }
            } else {
                pinchPicture(recognizer, scale: scale)
            }
        case .ended, .cancelled, .failed:
            // The back camera changes its lens only now, never in the middle of a pinch.
            if let camera = pinchedCamera, snapshot.shownTwice == nil, let factor = zoom(of: camera)?.factor {
                setZoom(factor, of: camera, settles: true)
            }
            pinchedCamera = nil
            updateZoom()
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

    /// The camera of the large picture at this place; nil on the small one, which a pinch resizes or crops.
    private func largePicture(at point: LayoutPoint) -> CameraPosition? {
        let layout = engine.layout
        if let pip = layout.pipIndex, layout.panes[pip].frame.contains(point, margin: LayoutLimits.pipPinchMargin) {
            return nil
        }
        return layout.paneIndex(at: point).map { layout.panes[$0].camera }
    }

    private func pinchPicture(_ recognizer: UIPinchGestureRecognizer, scale: Double) {
        guard snapshot.mode == .dual else { return }
        var point = canvasPoint(recognizer)
        // A pinch that began on the small picture stays with it: the large one must not be cropped on the way out.
        let layout = engine.layout
        if snapshot.shownTwice == nil, let pip = layout.pipIndex {
            point = layout.panes[pip].frame.center
        }
        let aspect = snapshot.canvas.aspect
        // The canvas is turned against the view by an odd number of quarter turns: its axes swap.
        let turned = mapping.quarterTurns % 2 == 1
        let viewAxis = pinchAxis
        let zoomsPiP = isChoosingSection
        var resizedPiP = false
        update { layout in
            resizedPiP = layout.pinch(
                scale: scale,
                at: point,
                axis: viewAxis,
                turned: turned,
                choosingSection: zoomsPiP,
                canvasAspect: aspect
            )
        }
        if resizedPiP {
            pinchedPiP = true
        }
    }

    /// A tap on the small picture starts choosing its section, the next one anywhere ends it. A tap on any other
    /// picture focuses there and measures the light.
    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard snapshot.isReady else { return }
        let point = canvasPoint(recognizer)
        if isChoosingSection {
            setChoosingSection(false)
        } else if let pip = engine.layout.pipIndex, engine.layout.panes[pip].frame.contains(point) {
            setChoosingSection(true)
        } else if isOnCanvas(recognizer) {
            focus(at: point)
        }
    }

    /// The bars around the picture belong to no camera.
    private func isOnCanvas(_ recognizer: UIGestureRecognizer) -> Bool {
        let location = recognizer.location(in: previewView)
        let size = previewView.bounds.size
        guard size.width > 0, size.height > 0 else { return false }
        return mapping.displayRect.contains(LayoutPoint(
            x: Double(location.x / size.width),
            y: Double(location.y / size.height)
        ))
    }

    @objc private func handleDoubleTap() {
        if snapshot.mode == .dual, snapshot.shownTwice == nil {
            update { layout in
                layout.swap()
                // Each camera keeps its zoom; the crop zoom belongs to the small picture.
                layout.parkCropZooms(&parkedCrops)
            }
        } else if snapshot.mode == .dual {
            guard !snapshot.isRecording, !snapshot.isStarting else { return }
            SettingsStore.shared.update { $0.sameCamera = $0.sameCamera.other }
        } else if !snapshot.isRecording {
            SettingsStore.shared.update { $0.singleCamera = $0.singleCamera.other }
        }
    }

    /// Locks focus and exposure at the place.
    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        focus(at: canvasPoint(recognizer), locks: true)
    }

    private func presentLayouts() {
        guard snapshot.mode == .dual else { return }
        cancelCountdown()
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
        let followsFace = SettingsStore.shared.settings.followFace
        for (preset, key) in presets {
            let action = UIAlertAction(title: L10n.tr(key), style: .default) { [weak self] _ in
                self?.setChoosingLayout(false)
                self?.parkedCrops = [:]
                self?.update { $0.choose(preset, style: style, followsFace: followsFace, canvasAspect: aspect) }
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
                self?.setChoosingLayout(false)
                self?.update {
                    $0.choosePiPShape(
                        shape,
                        style: style,
                        followsFace: followsFace,
                        canvasAspect: aspect,
                        insets: insets
                    )
                }
            }
            action.accessibilityIdentifier = identifier
            sheet.addAction(action)
        }
        sheet.addAction(UIAlertAction(title: L10n.tr("common.cancel"), style: .cancel) { [weak self] _ in
            self?.setChoosingLayout(false)
        })
        sheet.popoverPresentationController?.sourceView = previewView
        // A tap beside the sheet closes it too.
        sheet.popoverPresentationController?.delegate = self
        setChoosingLayout(true)
        present(sheet, animated: true)
    }
}

extension CaptureViewController: UIPopoverPresentationControllerDelegate {
    func presentationControllerDidDismiss(_: UIPresentationController) {
        setChoosingLayout(false)
    }
}

extension CaptureViewController: UIGestureRecognizerDelegate {
    /// The small picture has no place to lock: a finger that rests on it can still move it.
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer is UILongPressGestureRecognizer else { return true }
        guard snapshot.isReady, !isChoosingSection, isOnCanvas(recognizer) else { return false }
        guard let pip = engine.layout.pipIndex else { return true }
        return !engine.layout.panes[pip].frame.contains(canvasPoint(recognizer))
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

/// Takes only the touches its buttons want; the others belong to the picture below.
final class StatusStack: UIStackView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        arrangedSubviews.contains { view in
            !view.isHidden && view.isUserInteractionEnabled && view.point(inside: convert(point, to: view), with: event)
        }
    }
}

/// Says that focus and exposure are locked; a tap gives them back to the camera. Easier to hit than it looks.
final class LockButton: UIButton {
    init() {
        super.init(frame: .zero)
        var configuration = UIButton.Configuration.filled()
        configuration.title = L10n.tr("capture.exposure.locked")
        configuration.baseBackgroundColor = .systemYellow
        configuration.baseForegroundColor = .black
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        configuration.background.cornerRadius = 6
        configuration.cornerStyle = .fixed
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .systemFont(ofSize: 13, weight: .semibold)
            return attributes
        }
        self.configuration = configuration
        accessibilityIdentifier = "capture.exposure.locked"
        accessibilityLabel = L10n.tr("capture.exposure.locked.label")
        accessibilityHint = L10n.tr("capture.exposure.locked.hint")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func point(inside point: CGPoint, with _: UIEvent?) -> Bool {
        bounds.insetBy(dx: -10, dy: -10).contains(point)
    }
}

/// The resize handle on the corner of the small picture, easier to hit than it looks.
final class HandleView: UIImageView {
    override func point(inside point: CGPoint, with _: UIEvent?) -> Bool {
        bounds.insetBy(dx: -10, dy: -10).contains(point)
    }
}
