import JanusKit
import Photos
import UIKit

final class SettingsViewController: UITableViewController {
    private enum Row {
        case mode
        case secondSource
        case camera
        case resolution
        case frameRate
        case dynamicRange
        case videoQuality
        case sound
        case stabilization
        case digitalZoom
        case lowPower
        case saveMode
        case photoSize
        case photoSaveMode
        case layout
        case followFace
        case mirror
        case deleteFromPhotos
        case location
        case pipRoundness
        case pipFeather
        case grid
        case level
        case volumeButtons
        case diagnostics
        case version
    }

    private struct Group {
        var header: String?
        var footer: String?
        var rows: [Row]
    }

    private struct Option {
        var title: String
        var isSelected: Bool
        var reason: String?
        var change: (inout AppSettings) -> Void
    }

    private let engine: CaptureEngine
    private var groups: [Group] = []
    private var observers: [any NSObjectProtocol] = []
    private var isSliding = false

    init(engine: CaptureEngine) {
        self.engine = engine
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.tr("settings.title")
        let done = UIBarButtonItem(
            title: L10n.tr("settings.done"),
            style: .done,
            target: self,
            action: #selector(doneTapped)
        )
        done.accessibilityIdentifier = "settings.done"
        navigationItem.rightBarButtonItem = done
        tableView.accessibilityIdentifier = "settings.table"
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self], action: #selector(textSizeChanged))
        rebuild()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
        guard observers.isEmpty else { return }
        // The app becomes active again after the permissions were changed in the system settings.
        let names = [
            SettingsStore.didChange,
            UIApplication.didBecomeActiveNotification,
            CaptureEngine.stabilizationDidChange,
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.reload() }
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
    }

    // MARK: Model

    private var settings: AppSettings {
        SettingsStore.shared.settings
    }

    private var activeMode: CaptureMode {
        engine.snapshot.multiCamSupported ? settings.mode : .single
    }

    private var showsOneCameraTwice: Bool {
        activeMode == .dual && settings.showsOneCameraTwice
    }

    /// What the telephoto lens shows, where a recording with two cameras can be without it; nil without such a lens.
    private var telephotoFactor: String? {
        guard activeMode == .dual,
              let lens = engine.snapshot.zoom[.back]?.lenses.first(where: { $0.lens == .telephoto })
        else { return nil }
        return ZoomText.number(lens.factor, separator: Locale.current.decimalSeparator ?? ".")
    }

    private var isRecording: Bool {
        engine.snapshot.isRecording
    }

    /// Why front and back sound cannot work with these cameras, as the key of the text that says so.
    private var soundLockedReason: String? {
        let plan = SoundPlan(
            setting: .frontAndBack,
            mode: activeMode,
            second: settings.secondSource,
            hasSidePorts: true
        )
        guard plan.fallback != nil else { return nil }
        return activeMode == .single ? "settings.sound.locked.single" : "settings.sound.locked.second"
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private func rebuild() {
        let multiCam = engine.snapshot.multiCamSupported
        var cameraRows: [Row] = []
        if multiCam {
            cameraRows.append(.mode)
            if activeMode == .dual {
                cameraRows.append(.secondSource)
            }
        }
        if activeMode == .single || showsOneCameraTwice {
            cameraRows.append(.camera)
        }
        cameraRows.append(.mirror)
        var cameraFooter = multiCam ? ["settings.mode.footer"] : []
        if isLocked(.mirror) {
            cameraFooter.append("settings.mirror.locked")
        }
        var photoFooter = ["settings.photo.footer"]
        if isLocked(.photoSaveMode) {
            photoFooter.append("settings.saveMode.forced")
        }
        var soundFooter = ["settings.sound.footer"]
        if let soundLockedReason {
            soundFooter.append(soundLockedReason)
        }
        // One picture is always one file.
        var savingFooter: [String] = []
        if activeMode == .dual {
            savingFooter.append(showsOneCameraTwice ? "settings.saving.footer.same" : "settings.saving.footer")
        }
        savingFooter += ["settings.deleteFromPhotos.footer", "settings.location.footer"]
        var videoFooter = ["settings.video.footer", "settings.stabilization.footer"]
        if settings.stabilization, engine.snapshot.stabilizationUnavailable {
            videoFooter.append("settings.stabilization.unavailable")
        }
        var videoRows: [Row] = [.resolution, .frameRate, .dynamicRange, .videoQuality, .stabilization]
        var zoomNote: String?
        if let telephotoFactor {
            videoRows.append(.digitalZoom)
            zoomNote = L10n.format("settings.digitalZoom.footer", telephotoFactor)
        }

        var result = [
            group(
                multiCam ? "settings.section.cameras" : "settings.section.camera",
                footer: cameraFooter,
                rows: cameraRows
            ),
            group(
                "settings.section.video",
                footer: videoFooter,
                note: zoomNote,
                rows: videoRows
            ),
            group("settings.section.sound", footer: soundFooter, rows: [.sound]),
            group(
                "settings.section.photo",
                footer: photoFooter,
                rows: activeMode == .dual ? [.photoSize, .photoSaveMode] : [.photoSize]
            ),
        ]
        if activeMode == .dual {
            result.append(group(
                "settings.section.pip",
                footer: ["settings.pip.footer", "settings.followFace.footer"],
                rows: [.layout, .followFace, .pipRoundness, .pipFeather]
            ))
        }
        result.append(group(
            "settings.section.viewfinder",
            footer: ["settings.viewfinder.footer"],
            rows: [.grid, .level, .volumeButtons, .lowPower]
        ))
        result.append(group(
            "settings.section.saving",
            footer: savingFooter,
            rows: [.saveMode, .deleteFromPhotos, .location]
        ))
        result.append(group("settings.section.about", footer: [], rows: [.diagnostics, .version]))
        groups = result
    }

    private func group(_ header: String, footer: [String], note: String? = nil, rows: [Row]) -> Group {
        let text = (footer.map { L10n.tr($0) } + [note].compactMap(\.self)).joined(separator: "\n\n")
        return Group(header: L10n.tr(header), footer: text.isEmpty ? nil : text, rows: rows)
    }

    private func reload() {
        // A reload would take the slider away from under the finger.
        guard !isSliding else { return }
        engine.location?.switchOffIfDenied()
        rebuild()
        tableView.reloadData()
    }

    @objc private func textSizeChanged() {
        reload()
    }

    private func item(at indexPath: IndexPath) -> Row {
        groups[indexPath.section].rows[indexPath.row]
    }

    private func isLocked(_ row: Row) -> Bool {
        switch row {
        case .mode, .secondSource, .camera, .resolution, .frameRate, .dynamicRange, .videoQuality, .stabilization,
             .lowPower, .photoSize:
            isRecording
        case .sound:
            isRecording || soundLockedReason != nil
        case .photoSaveMode:
            showsOneCameraTwice
        case .mirror:
            activeMode == .dual && !settings.secondSource.isMirrored
                && !(showsOneCameraTwice && settings.sameCamera == .front)
        case .saveMode, .layout, .diagnostics, .version, .pipRoundness, .pipFeather, .deleteFromPhotos, .location,
             .grid, .level, .volumeButtons, .followFace, .digitalZoom:
            false
        }
    }

    private func isSelectable(_ row: Row) -> Bool {
        switch row {
        case .mirror, .lowPower, .version, .videoQuality, .stabilization, .pipRoundness, .pipFeather,
             .deleteFromPhotos, .location, .grid, .level, .followFace, .digitalZoom:
            false
        case .mode, .secondSource, .camera, .resolution, .frameRate, .dynamicRange, .sound, .saveMode, .layout,
             .diagnostics, .photoSize, .photoSaveMode, .volumeButtons:
            !isLocked(row)
        }
    }

    private func symbol(_ row: Row) -> String {
        switch row {
        case .mode: "square.on.square"
        case .secondSource: "camera.on.rectangle"
        case .camera: "camera"
        case .mirror: "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .resolution: "4k.tv"
        case .frameRate: "speedometer"
        case .dynamicRange: "circle.lefthalf.filled"
        case .videoQuality: "slider.horizontal.3"
        case .sound: "mic"
        case .stabilization: "hand.raised"
        case .digitalZoom: "plus.magnifyingglass"
        case .photoSize: "photo"
        case .saveMode, .photoSaveMode: "square.and.arrow.down"
        case .layout: "pip"
        case .followFace: "face.dashed"
        case .pipRoundness: "app"
        case .pipFeather: "circle.dashed"
        case .grid: "grid"
        case .level: "level"
        case .volumeButtons: "speaker.wave.2"
        case .lowPower: "leaf"
        case .deleteFromPhotos: "trash"
        case .location: "location"
        case .diagnostics: "stethoscope"
        case .version: "info.circle"
        }
    }

    // MARK: Labels

    private func rowTitle(_ row: Row) -> String {
        switch row {
        case .mode: L10n.tr("settings.mode")
        case .secondSource: L10n.tr("settings.second")
        case .camera: L10n.tr("settings.camera")
        case .resolution: L10n.tr("settings.resolution")
        case .frameRate: L10n.tr("settings.frameRate")
        case .dynamicRange: L10n.tr("settings.dynamicRange")
        case .videoQuality: L10n.tr("settings.videoQuality")
        case .sound: L10n.tr("settings.sound")
        case .stabilization: L10n.tr("settings.stabilization")
        case .digitalZoom: L10n.format("settings.digitalZoom", telephotoFactor ?? "")
        case .lowPower: L10n.tr("settings.lowPower")
        case .saveMode: L10n.tr("settings.saveMode")
        case .photoSize: L10n.tr("settings.photoSize")
        case .photoSaveMode: L10n.tr("settings.saveMode")
        case .layout: L10n.tr("settings.layout")
        case .followFace: L10n.tr("settings.followFace")
        case .mirror: L10n.tr("settings.mirror")
        case .deleteFromPhotos: L10n.tr("settings.deleteFromPhotos")
        case .location: L10n.tr("settings.location")
        case .pipRoundness: L10n.tr("settings.pipRoundness")
        case .pipFeather: L10n.tr("settings.pipFeather")
        case .grid: L10n.tr("settings.grid")
        case .level: L10n.tr("settings.level")
        case .volumeButtons: L10n.tr("settings.volumeButtons")
        case .diagnostics: L10n.tr("settings.diagnostics")
        case .version: L10n.tr("settings.version")
        }
    }

    private func identifier(_ row: Row) -> String {
        switch row {
        case .mode: "settings.mode"
        case .secondSource: "settings.second"
        case .camera: "settings.camera"
        case .resolution: "settings.resolution"
        case .frameRate: "settings.frameRate"
        case .dynamicRange: "settings.dynamicRange"
        case .videoQuality: "settings.videoQuality"
        case .sound: "settings.sound"
        case .stabilization: "settings.stabilization"
        case .digitalZoom: "settings.digitalZoom"
        case .lowPower: "settings.lowPower"
        case .saveMode: "settings.saveMode"
        case .photoSize: "settings.photoSize"
        case .photoSaveMode: "settings.photoSaveMode"
        case .layout: "settings.layout"
        case .followFace: "settings.followFace"
        case .mirror: "settings.mirror"
        case .deleteFromPhotos: "settings.deleteFromPhotos"
        case .location: "settings.location"
        case .pipRoundness: "settings.pipRoundness"
        case .pipFeather: "settings.pipFeather"
        case .grid: "settings.grid"
        case .level: "settings.level"
        case .volumeButtons: "settings.volumeButtons"
        case .diagnostics: "settings.diagnostics"
        case .version: "settings.version"
        }
    }

    private func valueText(_ row: Row) -> String? {
        let current = settings
        let capture = current.capture(for: activeMode)
        switch row {
        case .mode: return label(current.mode)
        case .secondSource: return label(current.secondSource)
        case .camera: return label(showsOneCameraTwice ? current.sameCamera : current.singleCamera)
        case .resolution: return label(capture.resolution)
        case .frameRate: return label(capture.frameRate)
        case .dynamicRange: return label(capture.dynamicRange)
        case .sound: return label(soundLockedReason == nil ? current.sound : .everything)
        case .saveMode: return videoLabel(current.saveMode)
        case .photoSize: return label(current.photoResolution)
        case .photoSaveMode:
            let saveMode: SaveMode = isLocked(.photoSaveMode) ? .composited : current.photoSaveMode
            return label(saveMode)
        case .layout: return label(current.defaultLayout)
        case .videoQuality: return qualityText(current.videoQuality)
        case .volumeButtons: return label(current.volumeButtons)
        case .version: return versionText
        case .mirror, .lowPower, .stabilization, .diagnostics, .pipRoundness, .pipFeather, .deleteFromPhotos,
             .location, .grid, .level, .followFace, .digitalZoom:
            return nil
        }
    }

    /// What a step means for the format the settings choose: bitrate and file size.
    private func qualityText(_ quality: VideoQuality) -> String? {
        let mode = activeMode
        let second: SecondSource = mode == .dual ? settings.secondSource : .front
        let resolved = engine.snapshot.table.resolve(settings.capture(for: mode), mode: mode, second: second)
        guard let entry = resolved?.entry ?? engine.snapshot.active else { return nil }
        let bitrate = StoragePolicy.bitrate(
            canvas: entry.rung.resolution.canvas(portrait: true),
            frameRate: entry.rung.frameRate,
            range: entry.range,
            quality: quality
        )
        let megabits = Int((Double(bitrate) / 1_000_000).rounded())
        let megabytes = Int((Double(bitrate) * 60 / 8 / 1_000_000).rounded())
        return L10n.format("settings.videoQuality.value", megabits, megabytes)
    }

    private func label(_ value: CaptureMode) -> String {
        switch value {
        case .dual: L10n.tr("settings.mode.dual")
        case .single: L10n.tr("settings.mode.single")
        }
    }

    private func label(_ value: SecondSource) -> String {
        switch value {
        case .front: L10n.tr("settings.second.front")
        case .ultraWide: L10n.tr("settings.second.ultraWide")
        case .telephoto: L10n.tr("settings.second.telephoto")
        case .same: L10n.tr("settings.second.same")
        }
    }

    private func label(_ value: CameraPosition) -> String {
        switch value {
        case .back: L10n.tr("settings.camera.back")
        case .front: L10n.tr("settings.camera.front")
        }
    }

    private func label(_ value: ResolutionSetting) -> String {
        guard let resolution = value.resolution else { return L10n.tr("settings.auto") }
        return resolution.label
    }

    private func label(_ value: FrameRateSetting) -> String {
        guard let rate = value.frameRate else { return L10n.tr("settings.auto") }
        return L10n.format("settings.frameRate.value", rate)
    }

    private func label(_ value: DynamicRange) -> String {
        switch value {
        case .sdr: L10n.tr("settings.sdr")
        case .hlg: L10n.tr("settings.hdr")
        }
    }

    /// One camera shown twice has no second file: instead of two files it saves the video without the small picture.
    private func videoLabel(_ value: SaveMode) -> String {
        showsOneCameraTwice && value == .twoFiles ? L10n.tr("settings.saveMode.clean") : label(value)
    }

    private func label(_ value: SaveMode) -> String {
        switch value {
        case .composited: L10n.tr("settings.saveMode.composited")
        case .twoFiles: L10n.tr("settings.saveMode.twoFiles")
        }
    }

    private func label(_ value: SoundSource) -> String {
        switch value {
        case .everything: L10n.tr("settings.sound.everything")
        case .frontAndBack: L10n.tr("settings.sound.frontAndBack")
        }
    }

    private func label(_ value: PhotoResolution) -> String {
        guard let megapixels = value.megapixels else { return L10n.tr("settings.photoSize.largest") }
        return L10n.format("settings.photoSize.value", megapixels)
    }

    private func label(_ value: LayoutPreset) -> String {
        switch value {
        case .pip: L10n.tr("capture.layout.pip")
        case .sideBySide: L10n.tr("capture.layout.sideBySide")
        case .topBottom: L10n.tr("capture.layout.topBottom")
        }
    }

    private func label(_ value: VolumeButtonAction) -> String {
        switch value {
        case .video: L10n.tr("settings.volumeButtons.video")
        case .photo: L10n.tr("settings.volumeButtons.photo")
        }
    }

    private func describe(_ capture: CaptureSettings) -> String {
        var parts: [String] = []
        if let resolution = capture.resolution.resolution {
            parts.append(resolution.label)
        }
        if let rate = capture.frameRate.frameRate {
            parts.append(parts.isEmpty ? label(capture.frameRate) : String(rate))
        }
        if capture.dynamicRange == .hlg || parts.isEmpty {
            parts.append(label(capture.dynamicRange))
        }
        return parts.joined(separator: " ")
    }

    // MARK: Options

    private func options(for row: Row) -> [Option] {
        let current = settings
        let mode = activeMode
        let capture = current.capture(for: mode)
        let table = engine.snapshot.table
        let second: SecondSource = mode == .dual ? current.secondSource : .front
        var result: [Option] = []
        switch row {
        case .mode:
            for value in CaptureMode.allCases {
                result.append(Option(
                    title: label(value),
                    isSelected: current.mode == value,
                    reason: nil,
                    change: { $0.mode = value }
                ))
            }
        case .secondSource:
            for value in SecondSource.allCases {
                result.append(Option(
                    title: label(value),
                    isSelected: current.secondSource == value,
                    reason: unavailableReason(of: value, table: table),
                    change: { $0.secondSource = value }
                ))
            }
        case .camera:
            let twice = showsOneCameraTwice
            for value in CameraPosition.allCases {
                result.append(Option(
                    title: label(value),
                    isSelected: (twice ? current.sameCamera : current.singleCamera) == value,
                    reason: nil,
                    change: { settings in
                        if twice {
                            settings.sameCamera = value
                        } else {
                            settings.singleCamera = value
                        }
                    }
                ))
            }
        case .resolution:
            for value in ResolutionSetting.allCases {
                var candidate = capture
                candidate.resolution = value
                result.append(videoOption(
                    title: label(value),
                    candidate: candidate,
                    isAuto: value == .auto,
                    isSelected: capture.resolution == value,
                    mode: mode,
                    second: second,
                    table: table
                ))
            }
        case .frameRate:
            for value in FrameRateSetting.allCases {
                var candidate = capture
                candidate.frameRate = value
                result.append(videoOption(
                    title: label(value),
                    candidate: candidate,
                    isAuto: value == .auto,
                    isSelected: capture.frameRate == value,
                    mode: mode,
                    second: second,
                    table: table
                ))
            }
        case .dynamicRange:
            for value in DynamicRange.allCases {
                var candidate = capture
                candidate.dynamicRange = value
                result.append(videoOption(
                    title: label(value),
                    candidate: candidate,
                    isAuto: false,
                    isSelected: capture.dynamicRange == value,
                    mode: mode,
                    second: second,
                    table: table
                ))
            }
        case .sound:
            for value in SoundSource.allCases {
                result.append(Option(
                    title: label(value),
                    isSelected: current.sound == value,
                    reason: nil,
                    change: { $0.sound = value }
                ))
            }
        case .saveMode:
            for value in SaveMode.allCases {
                result.append(Option(
                    title: videoLabel(value),
                    isSelected: current.saveMode == value,
                    reason: nil,
                    change: { $0.saveMode = value }
                ))
            }
        case .photoSize:
            for value in PhotoResolution.allCases {
                result.append(Option(
                    title: label(value),
                    isSelected: current.photoResolution == value,
                    reason: nil,
                    change: { $0.photoResolution = value }
                ))
            }
        case .photoSaveMode:
            for value in SaveMode.allCases {
                result.append(Option(
                    title: label(value),
                    isSelected: current.photoSaveMode == value,
                    reason: nil,
                    change: { $0.photoSaveMode = value }
                ))
            }
        case .layout:
            for value in LayoutPreset.allCases {
                result.append(Option(
                    title: label(value),
                    isSelected: current.defaultLayout == value,
                    reason: nil,
                    change: { $0.defaultLayout = value }
                ))
            }
        case .volumeButtons:
            for value in VolumeButtonAction.allCases {
                result.append(Option(
                    title: label(value),
                    isSelected: current.volumeButtons == value,
                    reason: nil,
                    change: { $0.volumeButtons = value }
                ))
            }
        case .mirror, .lowPower, .diagnostics, .version, .videoQuality, .stabilization, .pipRoundness, .pipFeather,
             .deleteFromPhotos, .location, .grid, .level, .followFace, .digitalZoom:
            break
        }
        return result
    }

    private func videoOption(
        title: String,
        candidate: CaptureSettings,
        isAuto: Bool,
        isSelected: Bool,
        mode: CaptureMode,
        second: SecondSource,
        table: CapabilityTable
    ) -> Option {
        var reason: String?
        if !isAuto, table.hasEntries(mode: mode, second: second),
           !table.isSelectable(candidate, mode: mode, second: second)
        {
            reason = unavailableReason(for: candidate, title: title, mode: mode)
        }
        return Option(
            title: title,
            isSelected: isSelected,
            reason: reason,
            change: { $0.setCapture(candidate, for: mode) }
        )
    }

    private func unavailableReason(of value: SecondSource, table: CapabilityTable) -> String? {
        switch engine.source.availability(of: value) {
        case .noDevice: return L10n.tr("settings.second.noDevice")
        case .notTogether: return L10n.tr("settings.second.notTogether")
        case .available: break
        }
        let measured = table.hasEntries(mode: .dual, second: value)
        let usable = DynamicRange.allCases.contains { table.supportsAny(mode: .dual, range: $0, second: value) }
        return measured && !usable ? L10n.tr("settings.second.noFormat") : nil
    }

    private func unavailableReason(for candidate: CaptureSettings, title: String, mode: CaptureMode) -> String {
        let combination = describe(candidate)
        let isDual = mode == .dual
        if combination == title {
            return L10n.tr(isDual ? "settings.unavailable.dual" : "settings.unavailable.single")
        }
        let key = isDual ? "settings.unavailable.combo.dual" : "settings.unavailable.combo.single"
        return L10n.format(key, combination)
    }

    /// The select of a row: a button that shows the current value and opens the choices as a menu.
    private func makeMenuButton(for row: Row, list: [Option], locked: Bool) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = valueText(row)
        configuration.image = UIImage(systemName: "chevron.up.chevron.down")
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 5
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(scale: .small)
        configuration.baseForegroundColor = locked ? .tertiaryLabel : .secondaryLabel
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 0)
        let button = UIButton(configuration: configuration)
        var actions: [UIAction] = []
        for (index, option) in list.enumerated() {
            let action = UIAction(title: option.title) { [weak self] _ in
                self?.choose(row, index: index)
            }
            action.state = option.isSelected ? .on : .off
            if let reason = option.reason {
                action.subtitle = reason
                action.attributes = .disabled
            }
            actions.append(action)
        }
        button.menu = UIMenu(children: actions)
        button.showsMenuAsPrimaryAction = true
        button.isEnabled = !locked
        button.accessibilityIdentifier = identifier(row) + ".menu"
        button.accessibilityLabel = rowTitle(row)
        button.accessibilityValue = valueText(row)
        button.sizeToFit()
        return button
    }

    private func makeSlider(for row: Row) -> UISlider {
        let slider = UISlider(frame: CGRect(x: 0, y: 0, width: 140, height: 30))
        slider.minimumValue = 0
        slider.maximumValue = 1
        let style = settings.pipStyle
        let isFeather = identifier(row) == identifier(.pipFeather)
        slider.value = Float(isFeather ? style.feather : style.roundness)
        slider.accessibilityIdentifier = identifier(row)
        slider.accessibilityLabel = rowTitle(row)
        let changed = isFeather ? #selector(featherChanged(_:)) : #selector(roundnessChanged(_:))
        slider.addTarget(self, action: changed, for: .valueChanged)
        slider.addTarget(self, action: #selector(slidingBegan), for: .touchDown)
        slider.addTarget(
            self,
            action: #selector(slidingEnded),
            for: [.touchUpInside, .touchUpOutside, .touchCancel]
        )
        return slider
    }

    private func makeQualitySlider() -> UISlider {
        let slider = UISlider(frame: CGRect(x: 0, y: 0, width: 150, height: 30))
        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.trackConfiguration = UISlider.TrackConfiguration(
            allowsTickValuesOnly: true,
            neutralValue: 0,
            enabledRange: 0 ... 1,
            numberOfTicks: VideoQuality.allCases.count
        )
        slider.value = Float(settings.videoQuality.position)
        slider.accessibilityIdentifier = identifier(.videoQuality)
        slider.accessibilityLabel = rowTitle(.videoQuality)
        slider.accessibilityValue = valueText(.videoQuality)
        slider.addTarget(self, action: #selector(qualityChanged(_:)), for: .valueChanged)
        slider.addTarget(self, action: #selector(slidingBegan), for: .touchDown)
        slider.addTarget(
            self,
            action: #selector(slidingEnded),
            for: [.touchUpInside, .touchUpOutside, .touchCancel]
        )
        return slider
    }

    @objc private func qualityChanged(_ sender: UISlider) {
        let quality = VideoQuality(position: Double(sender.value))
        guard quality != settings.videoQuality else { return }
        SettingsStore.shared.update { $0.videoQuality = quality }
        let text = qualityText(quality)
        sender.accessibilityValue = text
        // The table does not reload while a finger is on the slider: only the numbers of this row follow.
        for cell in tableView.visibleCells where sender.isDescendant(of: cell) {
            guard var content = cell.contentConfiguration as? UIListContentConfiguration else { continue }
            content.secondaryText = text
            cell.contentConfiguration = content
        }
    }

    @objc private func slidingBegan() {
        isSliding = true
    }

    @objc private func slidingEnded() {
        isSliding = false
    }

    @objc private func roundnessChanged(_ sender: UISlider) {
        let value = Double(sender.value)
        SettingsStore.shared.update { $0.pipStyle.roundness = value }
    }

    @objc private func featherChanged(_ sender: UISlider) {
        let value = Double(sender.value)
        SettingsStore.shared.update { $0.pipStyle.feather = value }
    }

    private func choose(_ row: Row, index: Int) {
        let list = options(for: row)
        guard list.indices.contains(index), list[index].reason == nil else { return }
        SettingsStore.shared.update(list[index].change)
    }

    // MARK: Actions

    @objc private func doneTapped() {
        dismiss(animated: true)
    }

    /// Deleting needs full access to the photo library: asked for when the setting is turned on, which goes off
    /// again without it.
    @objc private func deleteFromPhotosChanged(_ sender: UISwitch) {
        let value = sender.isOn
        SettingsStore.shared.update { $0.deleteFromPhotos = value }
        guard value, AppEnvironment.savesToPhotos else { return }
        Task { [weak self] in
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard status != .authorized, status != .limited else { return }
            SettingsStore.shared.update { $0.deleteFromPhotos = false }
            self?.showDenied(.deleteFromPhotos, message: "permission.photos.denied")
        }
    }

    private func showDenied(_ row: Row, message: String) {
        let alert = UIAlertController(
            title: rowTitle(row),
            message: L10n.tr(message),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.tr("common.cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.tr("permission.openSettings"), style: .default) { _ in
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            UIApplication.shared.open(url)
        })
        present(alert, animated: true)
    }

    private func makeDeleteFromPhotosSwitch() -> UISwitch {
        let toggle = UISwitch()
        toggle.isOn = settings.deleteFromPhotos
        toggle.accessibilityIdentifier = identifier(.deleteFromPhotos)
        toggle.accessibilityLabel = rowTitle(.deleteFromPhotos)
        toggle.addTarget(self, action: #selector(deleteFromPhotosChanged(_:)), for: .valueChanged)
        return toggle
    }

    /// Saving the place needs the location permission: asked for when the setting is turned on, which goes off
    /// again without it.
    @objc private func locationChanged(_ sender: UISwitch) {
        let value = sender.isOn
        SettingsStore.shared.update { $0.location = value }
        guard value, let location = engine.location else { return }
        Task { [weak self] in
            guard await !location.requestAccess() else { return }
            SettingsStore.shared.update { $0.location = false }
            self?.showDenied(.location, message: "permission.location.denied")
        }
    }

    private func makeLocationSwitch() -> UISwitch {
        let toggle = UISwitch()
        toggle.isOn = settings.location && !(engine.location?.isDenied ?? false)
        toggle.accessibilityIdentifier = identifier(.location)
        toggle.accessibilityLabel = rowTitle(.location)
        toggle.addTarget(self, action: #selector(locationChanged(_:)), for: .valueChanged)
        return toggle
    }

    /// A row that only turns something on or off.
    private func makeSwitch(for row: Row, _ setting: WritableKeyPath<AppSettings, Bool> & Sendable) -> UISwitch {
        let toggle = UISwitch()
        toggle.isOn = settings[keyPath: setting]
        toggle.accessibilityIdentifier = identifier(row)
        toggle.accessibilityLabel = rowTitle(row)
        toggle.addAction(UIAction { action in
            guard let toggle = action.sender as? UISwitch else { return }
            let value = toggle.isOn
            SettingsStore.shared.update { $0[keyPath: setting] = value }
        }, for: .valueChanged)
        return toggle
    }

    // MARK: Table

    override func numberOfSections(in tableView: UITableView) -> Int {
        groups.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        groups[section].rows.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        groups[section].header
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        groups[section].footer
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = item(at: indexPath)
        let locked = isLocked(row)
        let cell = SettingsCell(style: .default, reuseIdentifier: nil)
        let control = makeControl(for: row, locked: locked)
        // The numbers of the quality row sit below its title: the slider needs the room beside it.
        var content = listContent(for: row, as: row == .videoQuality ? .subtitleCell() : .valueCell())
        // The button of a menu shows the value.
        if control is UIButton {
            content.secondaryText = nil
        }
        cell.contentConfiguration = content
        cell.accessoryView = control
        if let control {
            cell.whenCrowded = { [weak self] cell in
                self?.moveBelow(control, of: row, in: cell)
            }
        }
        if locked {
            cell.accessibilityTraits.insert(.notEnabled)
        }
        cell.accessibilityIdentifier = identifier(row)
        if isSelectable(row) {
            cell.selectionStyle = .default
        } else {
            cell.selectionStyle = .none
        }
        if row == .diagnostics {
            cell.accessoryType = .disclosureIndicator
        }
        return cell
    }

    private func listContent(for row: Row, as style: UIListContentConfiguration) -> UIListContentConfiguration {
        var content = style
        content.text = rowTitle(row)
        content.secondaryText = valueText(row)
        content.image = UIImage(systemName: symbol(row))
        if isLocked(row) {
            content.imageProperties.tintColor = .tertiaryLabel
            content.textProperties.color = .secondaryLabel
            content.secondaryTextProperties.color = .tertiaryLabel
        }
        return content
    }

    /// Where the control leaves a word of the title too little room: the value goes below the title, or the control
    /// does.
    private func moveBelow(_ control: UIControl, of row: Row, in cell: UITableViewCell) {
        if let menu = control as? UIButton {
            // The button keeps only its arrows.
            menu.configuration?.title = nil
            menu.sizeToFit()
            cell.contentConfiguration = listContent(for: row, as: .subtitleCell())
            cell.setNeedsLayout()
            return
        }
        guard var content = cell.contentConfiguration as? UIListContentConfiguration else { return }
        // Room under the text for the control, which moves from the end of the cell into it.
        let bottom = content.directionalLayoutMargins.bottom
        content.directionalLayoutMargins.bottom += control.bounds.height + 8
        cell.contentConfiguration = content
        cell.accessoryView = nil
        let view = cell.contentView
        control.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(control)
        control.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -bottom).isActive = true
        control.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor).isActive = true
        // A switch stays at the end of the row, a slider starts where the title does.
        if control is UISlider, let title = (view as? UIListContentView)?.textLayoutGuide {
            control.leadingAnchor.constraint(equalTo: title.leadingAnchor).isActive = true
        }
    }

    /// What sits at the end of a row; nil for one that only shows something or leads on.
    private func makeControl(for row: Row, locked: Bool) -> UIControl? {
        let control: UIControl
        switch row {
        case .mirror: control = makeSwitch(for: row, \.mirrorFront)
        case .lowPower: control = makeSwitch(for: row, \.lowPowerPreview)
        case .grid: control = makeSwitch(for: row, \.grid)
        case .level: control = makeSwitch(for: row, \.level)
        case .followFace: control = makeSwitch(for: row, \.followFace)
        case .stabilization: control = makeSwitch(for: row, \.stabilization)
        case .digitalZoom: control = makeSwitch(for: row, \.digitalZoom)
        case .deleteFromPhotos: control = makeDeleteFromPhotosSwitch()
        case .location: control = makeLocationSwitch()
        case .videoQuality: control = makeQualitySlider()
        case .pipRoundness, .pipFeather: control = makeSlider(for: row)
        case .mode, .secondSource, .camera, .resolution, .frameRate, .dynamicRange, .sound, .saveMode, .layout,
             .photoSize, .photoSaveMode, .volumeButtons:
            control = makeMenuButton(for: row, list: options(for: row), locked: locked)
        case .diagnostics, .version: return nil
        }
        control.isEnabled = !locked
        return control
    }

    override func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        isSelectable(item(at: indexPath)) ? indexPath : nil
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let row = item(at: indexPath)
        switch row {
        case .diagnostics:
            navigationController?.pushViewController(DiagnosticsViewController(engine: engine), animated: true)
        case .mode, .secondSource, .camera, .resolution, .frameRate, .dynamicRange, .sound, .saveMode, .layout,
             .photoSize, .photoSaveMode, .volumeButtons:
            (tableView.cellForRow(at: indexPath)?.accessoryView as? UIButton)?.performPrimaryAction()
        case .mirror, .lowPower, .version, .videoQuality, .stabilization, .pipRoundness, .pipFeather,
             .deleteFromPhotos, .location, .grid, .level, .followFace, .digitalZoom:
            break
        }
    }
}

/// A row of the settings. Laid out, it tells when its title would have to break inside a word: the margins and gaps
/// are the system's own, so only the laid out row knows.
private final class SettingsCell: UITableViewCell {
    /// What to do then, once.
    var whenCrowded: ((SettingsCell) -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        // Before the row is in a window its margins are not the real ones.
        guard window != nil, let change = whenCrowded, breaksTitle else { return }
        whenCrowded = nil
        change(self)
        // The table measures the row again.
        invalidateIntrinsicContentSize()
    }

    override func systemLayoutSizeFitting(
        _ targetSize: CGSize,
        withHorizontalFittingPriority horizontal: UILayoutPriority,
        verticalFittingPriority vertical: UILayoutPriority
    ) -> CGSize {
        // The table asks for the height before the first layout, at the width that decides what the row looks like.
        bounds.size.width = targetSize.width
        layoutIfNeeded()
        // Again, where that changed the row.
        layoutIfNeeded()
        return super.systemLayoutSizeFitting(
            targetSize,
            withHorizontalFittingPriority: horizontal,
            verticalFittingPriority: vertical
        )
    }

    private var breaksTitle: Bool {
        guard let list = contentView as? UIListContentView, let guide = list.textLayoutGuide,
              let content = list.configuration as? UIListContentConfiguration, let title = content.text
        else { return false }
        // The guide follows the label only after a layout.
        list.setNeedsLayout()
        list.layoutIfNeeded()
        // All zero: not laid out. A title squeezed to nothing still has its place.
        let frame = guide.layoutFrame
        let font = content.textProperties.font
        let longest = title.split(separator: " ")
            .map { (String($0) as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 0
        return frame != .zero && longest > frame.width + 1
    }
}
