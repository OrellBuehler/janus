@preconcurrency import AVFoundation
import AVKit
import JanusKit
import UIKit

final class LibraryViewController: UITableViewController {
    private static let cellIdentifier = "library.cell"
    /// Room for the picture of a recording: a standing one fills the height, a lying one the width.
    private static let thumbnailSize = CGSize(width: 84, height: 112)

    private var items: [LibraryItem] = []
    private var thumbnails: [String: UIImage] = [:]
    private var loading: Set<String> = []
    private var unavailable: Set<String> = []
    private let dateFormatter = DateFormatter()
    private let emptyLabel = UILabel()

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.tr("library.title")
        let done = UIBarButtonItem(
            title: L10n.tr("library.done"),
            style: .done,
            target: self,
            action: #selector(donePressed)
        )
        done.accessibilityIdentifier = "library.done"
        navigationItem.rightBarButtonItem = done
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .short
        emptyLabel.text = L10n.tr("library.empty")
        emptyLabel.font = .preferredFont(forTextStyle: .body)
        emptyLabel.adjustsFontForContentSizeCategory = true
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.accessibilityIdentifier = "library.empty"
        tableView.accessibilityIdentifier = "library.table"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: LibraryViewController.cellIdentifier)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(libraryDidChange),
            name: Library.didChange,
            object: nil
        )
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    @objc private func donePressed() {
        dismiss(animated: true)
    }

    @objc private func libraryDidChange() {
        reload()
    }

    private func reload() {
        items = Library.shared.items()
        let keys: Set<String> = Set(items.map(thumbnailKey))
        thumbnails = thumbnails.filter { keys.contains($0.key) }
        unavailable.removeAll()
        tableView.backgroundView = items.isEmpty ? emptyLabel : nil
        tableView.reloadData()
    }

    /// A recording kept as files gets a new picture with each edit.
    private func thumbnailKey(_ item: LibraryItem) -> String {
        "\(item.name)|\(item.revision?.timeIntervalSinceReferenceDate ?? 0)"
    }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        items.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(
            withIdentifier: LibraryViewController.cellIdentifier,
            for: indexPath
        )
        let item = items[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = item.name
        content.secondaryText = subtitle(for: item)
        content.secondaryTextProperties.numberOfLines = 2
        let size = LibraryViewController.thumbnailSize
        content.imageProperties.maximumSize = size
        content.imageProperties.reservedLayoutSize = size
        content.imageProperties.cornerRadius = 8
        content.imageToTextPadding = 14
        if let thumbnail = thumbnails[thumbnailKey(item)] {
            content.image = thumbnail
        } else {
            let symbol = item.kind == .photo ? "photo" : "video"
            content.image = UIImage(systemName: symbol)
            content.imageProperties.tintColor = .secondaryLabel
            loadThumbnail(for: item)
        }
        cell.contentConfiguration = content
        cell.accessibilityIdentifier = "library.row.\(item.name)"
        cell.accessoryView = shareButton(for: item)
        return cell
    }

    private func shareButton(for item: LibraryItem) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "square.and.arrow.up")
        let button = UIButton(configuration: configuration)
        button.accessibilityIdentifier = "library.share.\(item.name)"
        button.accessibilityLabel = L10n.tr("library.share")
        button.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        button.addAction(UIAction { [weak self, weak button] _ in
            guard let self else { return }
            share(item, from: button ?? tableView)
        }, for: .touchUpInside)
        return button
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard items.indices.contains(indexPath.row) else { return }
        open(items[indexPath.row])
    }

    override func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard items.indices.contains(indexPath.row) else { return nil }
        let item = items[indexPath.row]
        let action = UIContextualAction(
            style: .destructive,
            title: L10n.tr("library.delete")
        ) { [weak self] _, _, completion in
            self?.delete(item)
            completion(true)
        }
        return UISwipeActionsConfiguration(actions: [action])
    }

    override func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard items.indices.contains(indexPath.row) else { return nil }
        let item = items[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let openTitle = L10n.tr(item.isTwoFile ? "library.edit" : "library.play")
            let open = UIAction(title: openTitle, image: UIImage(systemName: "play")) { _ in
                self?.open(item)
            }
            let share = UIAction(title: L10n.tr("library.share"), image: UIImage(systemName: "square.and.arrow.up")) {
                _ in
                guard let self else { return }
                self.share(item, from: tableView.cellForRow(at: indexPath) ?? tableView)
            }
            let delete = UIAction(
                title: L10n.tr("library.delete"),
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in
                self?.confirmDelete(item)
            }
            return UIMenu(children: [open, share, delete])
        }
    }

    private func subtitle(for item: LibraryItem) -> String {
        let date = dateFormatter.string(from: item.date)
        let kind: String = if item.kind == .photo {
            L10n.tr(item.isTwoFile ? "library.kind.photo.two" : "library.kind.photo")
        } else if item.isCleanFile {
            L10n.tr("library.kind.video.clean")
        } else if item.isTwoFile {
            L10n.tr("library.kind.video.two")
        } else {
            L10n.tr("library.kind.video")
        }
        if item.isExported {
            return L10n.format("library.subtitle.exported", date, kind, L10n.tr("library.exported"))
        }
        return L10n.format("library.subtitle", date, kind)
    }

    private func loadThumbnail(for item: LibraryItem) {
        let key = thumbnailKey(item)
        guard thumbnails[key] == nil, !loading.contains(key), !unavailable.contains(key) else { return }
        loading.insert(key)
        Task { @MainActor [weak self] in
            let image = await LibraryThumbnailLoader.thumbnail(for: item)
            self?.thumbnailLoaded(image, key: key)
        }
    }

    private func thumbnailLoaded(_ image: UIImage?, key: String) {
        loading.remove(key)
        guard let row = items.firstIndex(where: { thumbnailKey($0) == key }) else { return }
        guard let image else {
            unavailable.insert(key)
            return
        }
        thumbnails[key] = image
        tableView.reloadRows(at: [IndexPath(row: row, section: 0)], with: .none)
    }

    /// A recording kept as files opens in the editor, a photo in a viewer, a video in the player.
    private func open(_ item: LibraryItem) {
        if item.isTwoFile {
            navigationController?.pushViewController(EditorViewController(item: item), animated: true)
            return
        }
        guard let file = item.primaryFile else { return }
        if item.kind == .photo {
            let photo = LibraryPhotoViewController(item: item, url: file)
            photo.onDelete = { [weak self] in
                self?.navigationController?.popViewController(animated: true)
                self?.delete(item)
            }
            navigationController?.pushViewController(photo, animated: true)
            return
        }
        let player = AVPlayer(url: file)
        let controller = AVPlayerViewController()
        controller.player = player
        present(controller, animated: true)
        player.play()
    }

    private func share(_ item: LibraryItem, from anchor: UIView) {
        present(LibraryViewController.shareSheet(for: item, from: anchor), animated: true)
    }

    /// The files of a recording, its export and its sidecar.
    static func shareSheet(for item: LibraryItem, from anchor: UIView) -> UIActivityViewController {
        var urls: [URL] = item.files
        let export = item.exportURL
        let alreadyListed = urls.contains { $0.path == export.path }
        if item.isExported, !alreadyListed {
            urls.append(export)
        }
        if let sidecar = item.sidecar {
            urls.append(sidecar)
        }
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = anchor
        controller.popoverPresentationController?.sourceRect = anchor.bounds
        return controller
    }

    private func confirmDelete(_ item: LibraryItem) {
        let alert = LibraryViewController.deleteAlert { [weak self] in
            self?.delete(item)
        }
        present(alert, animated: true)
    }

    static func deleteAlert(_ delete: @escaping () -> Void) -> UIAlertController {
        let fromPhotos = Library.deletesFromPhotos
        let alert = UIAlertController(
            title: L10n.tr("library.delete.title"),
            message: L10n.tr(fromPhotos ? "library.delete.message.photos" : "library.delete.message"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.tr("library.delete"), style: .destructive) { _ in
            delete()
        })
        alert.addAction(UIAlertAction(title: L10n.tr("common.cancel"), style: .cancel))
        return alert
    }

    private func delete(_ item: LibraryItem) {
        Library.shared.delete(item)
        thumbnails[thumbnailKey(item)] = nil
        guard let row = items.firstIndex(of: item) else { return }
        items.remove(at: row)
        tableView.deleteRows(at: [IndexPath(row: row, section: 0)], with: .automatic)
        tableView.backgroundView = items.isEmpty ? emptyLabel : nil
    }
}

private enum LibraryThumbnailLoader {
    static let side = 360

    /// Pictures are decoded one at a time on a queue of their own: a decoder that waits for other threads must not
    /// hold the threads of Swift concurrency (a software HEVC decoder hung the whole pool that way).
    private static let queue = DispatchQueue(label: "ch.orellbuehler.janus.thumbnails", qos: .utility)

    private static func decode<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    static func thumbnail(for item: LibraryItem) async -> UIImage? {
        if let url = item.sidecar, let image = await composed(item: item, sidecarURL: url) {
            return image
        }
        guard let file = item.primaryFile else { return nil }
        if item.kind == .photo {
            return await photo(url: file)
        }
        return await video(url: file)
    }

    /// A recording kept as files shows as it is composed, with the layout of the editor.
    private static func composed(item: LibraryItem, sidecarURL: URL) async -> UIImage? {
        guard let data = try? Data(contentsOf: sidecarURL), let sidecar = try? Sidecar.decode(data) else { return nil }
        let pictures: SourcePictures = if item.kind == .photo {
            await decode {
                SourcePictures.photos(sidecar: sidecar, directory: item.directory, maxPixels: side * 2)
            }
        } else {
            await SourcePictures.videoFrames(sidecar: sidecar, directory: item.directory, seconds: 0.3, maxPixels: side)
        }
        let time = item.kind == .photo ? 0 : 0.3
        let layout = FacePaths(sidecar).resolve(
            sidecar.timeline.layout(at: time),
            at: time,
            canvasAspect: sidecar.canvas.aspect,
            sourceAspect: pictures.aspect(of:)
        )
        let width = sidecar.canvas.isPortrait ? side * 3 / 4 : side
        let image = await decode {
            Unchecked(pictures.composed(layout: layout, sidecar: sidecar, width: width))
        }
        return image.value.map { UIImage(cgImage: $0) }
    }

    static func video(url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: side, height: side)
        do {
            let result = try await generator.image(at: .zero)
            return UIImage(cgImage: result.image)
        } catch {
            return nil
        }
    }

    static func photo(url: URL) async -> UIImage? {
        let path = url.path
        let size = CGSize(width: side, height: side)
        return await decode { () -> UIImage? in
            guard let image = UIImage(contentsOfFile: path) else { return nil }
            return image.preparingThumbnail(of: size)
        }
    }

    static func full(url: URL) async -> UIImage? {
        let path = url.path
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            let image = UIImage(contentsOfFile: path)
            return image?.preparingForDisplay() ?? image
        }
        return await task.value
    }
}

private final class LibraryPhotoViewController: UIViewController {
    var onDelete: (() -> Void)?
    private let item: LibraryItem
    private let url: URL
    private let imageView = UIImageView()

    init(item: LibraryItem, url: URL) {
        self.item = item
        self.url = url
        super.init(nibName: nil, bundle: nil)
        title = item.name
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        imageView.contentMode = .scaleAspectFit
        imageView.accessibilityIdentifier = "library.photo"
        imageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageView)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: guide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        ])
        let share = UIBarButtonItem(
            image: UIImage(systemName: "square.and.arrow.up"),
            style: .plain,
            target: self,
            action: #selector(shareTapped)
        )
        share.accessibilityLabel = L10n.tr("library.share")
        share.accessibilityIdentifier = "photo.share"
        let delete = UIBarButtonItem(
            image: UIImage(systemName: "trash"),
            style: .plain,
            target: self,
            action: #selector(deleteTapped)
        )
        delete.accessibilityLabel = L10n.tr("library.delete")
        delete.accessibilityIdentifier = "photo.delete"
        navigationItem.rightBarButtonItems = [share, delete]
        let file = url
        Task { @MainActor [weak self] in
            let image = await LibraryThumbnailLoader.full(url: file)
            self?.imageView.image = image
        }
    }

    @objc private func shareTapped() {
        present(LibraryViewController.shareSheet(for: item, from: view), animated: true)
    }

    @objc private func deleteTapped() {
        present(LibraryViewController.deleteAlert { [weak self] in self?.onDelete?() }, animated: true)
    }
}
