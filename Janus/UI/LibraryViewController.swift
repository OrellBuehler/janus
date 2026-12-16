@preconcurrency import AVFoundation
import AVKit
import JanusKit
import UIKit

final class LibraryViewController: UITableViewController {
    private static let cellIdentifier = "library.cell"
    private static let thumbnailPoints: CGFloat = 56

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
        let names: Set<String> = Set(items.map(\.name))
        thumbnails = thumbnails.filter { names.contains($0.key) }
        unavailable.removeAll()
        tableView.backgroundView = items.isEmpty ? emptyLabel : nil
        tableView.reloadData()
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
        let side = LibraryViewController.thumbnailPoints
        let size = CGSize(width: side, height: side)
        content.imageProperties.maximumSize = size
        content.imageProperties.reservedLayoutSize = size
        content.imageProperties.cornerRadius = 6
        if let thumbnail = thumbnails[item.name] {
            content.image = thumbnail
        } else {
            let symbol = item.kind == .photo ? "photo" : "video"
            content.image = UIImage(systemName: symbol)
            content.imageProperties.tintColor = .secondaryLabel
            loadThumbnail(for: item)
        }
        cell.contentConfiguration = content
        cell.accessibilityIdentifier = "library.row.\(item.name)"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard items.indices.contains(indexPath.row) else { return }
        let anchor: UIView = tableView.cellForRow(at: indexPath) ?? tableView
        presentActions(for: items[indexPath.row], from: anchor)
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

    private func subtitle(for item: LibraryItem) -> String {
        let date = dateFormatter.string(from: item.date)
        let kind: String = if item.kind == .photo {
            L10n.tr("library.kind.photo")
        } else if item.isCleanFile {
            L10n.tr("library.kind.video.clean")
        } else if item.isTwoFile {
            L10n.tr("library.kind.video.two")
        } else {
            L10n.tr("library.kind.video")
        }
        if FileManager.default.fileExists(atPath: item.exportURL.path) {
            return L10n.format("library.subtitle.exported", date, kind, L10n.tr("library.exported"))
        }
        return L10n.format("library.subtitle", date, kind)
    }

    private func loadThumbnail(for item: LibraryItem) {
        let name = item.name
        guard thumbnails[name] == nil, !loading.contains(name), !unavailable.contains(name) else { return }
        guard let file = item.primaryFile else { return }
        loading.insert(name)
        let isPhoto = item.kind == .photo
        Task { @MainActor [weak self] in
            let image = await LibraryThumbnailLoader.thumbnail(isPhoto: isPhoto, url: file)
            self?.thumbnailLoaded(image, name: name)
        }
    }

    private func thumbnailLoaded(_ image: UIImage?, name: String) {
        loading.remove(name)
        guard let row = items.firstIndex(where: { $0.name == name }) else { return }
        guard let image else {
            unavailable.insert(name)
            return
        }
        thumbnails[name] = image
        tableView.reloadRows(at: [IndexPath(row: row, section: 0)], with: .none)
    }

    private func presentActions(for item: LibraryItem, from anchor: UIView) {
        let sheet = UIAlertController(title: item.name, message: nil, preferredStyle: .actionSheet)
        sheet.view.accessibilityIdentifier = "library.actions"
        let backOnly = item.kind == .video && item.isTwoFile
            && !FileManager.default.fileExists(atPath: item.exportURL.path)
        let partKey = item.isCleanFile ? "library.play.clean" : "library.play.back"
        let playTitle = L10n.tr(backOnly ? partKey : "library.play")
        sheet.addAction(UIAlertAction(title: playTitle, style: .default) { [weak self] _ in
            self?.play(item)
        })
        sheet.addAction(UIAlertAction(title: L10n.tr("library.share"), style: .default) { [weak self] _ in
            self?.share(item, from: anchor)
        })
        if item.kind == .video, item.isTwoFile {
            sheet.addAction(UIAlertAction(title: L10n.tr("library.export"), style: .default) { [weak self] _ in
                self?.openExport(item)
            })
        }
        sheet.addAction(UIAlertAction(title: L10n.tr("library.delete"), style: .destructive) { [weak self] _ in
            self?.confirmDelete(item)
        })
        sheet.addAction(UIAlertAction(title: L10n.tr("common.cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = anchor
        sheet.popoverPresentationController?.sourceRect = anchor.bounds
        present(sheet, animated: true)
    }

    private func play(_ item: LibraryItem) {
        if item.kind == .photo {
            guard let file = item.primaryFile else { return }
            let photo = LibraryPhotoViewController(name: item.name, url: file)
            navigationController?.pushViewController(photo, animated: true)
            return
        }
        let exported = FileManager.default.fileExists(atPath: item.exportURL.path)
        let candidate: URL? = exported ? item.exportURL : item.primaryFile
        guard let url = candidate else { return }
        let player = AVPlayer(url: url)
        let controller = AVPlayerViewController()
        controller.player = player
        present(controller, animated: true)
        player.play()
    }

    private func share(_ item: LibraryItem, from anchor: UIView) {
        var urls: [URL] = item.files
        let export = item.exportURL
        let alreadyListed = urls.contains { $0.path == export.path }
        if FileManager.default.fileExists(atPath: export.path), !alreadyListed {
            urls.append(export)
        }
        if let sidecar = item.sidecar {
            urls.append(sidecar)
        }
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = anchor
        controller.popoverPresentationController?.sourceRect = anchor.bounds
        present(controller, animated: true)
    }

    private func openExport(_ item: LibraryItem) {
        navigationController?.pushViewController(ExportViewController(item: item), animated: true)
    }

    private func confirmDelete(_ item: LibraryItem) {
        let alert = UIAlertController(
            title: L10n.tr("library.delete.title"),
            message: L10n.tr("library.delete.message"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.tr("library.delete"), style: .destructive) { [weak self] _ in
            self?.delete(item)
        })
        alert.addAction(UIAlertAction(title: L10n.tr("common.cancel"), style: .cancel))
        present(alert, animated: true)
    }

    private func delete(_ item: LibraryItem) {
        Library.shared.delete(item)
        thumbnails[item.name] = nil
        guard let row = items.firstIndex(of: item) else { return }
        items.remove(at: row)
        tableView.deleteRows(at: [IndexPath(row: row, section: 0)], with: .automatic)
        tableView.backgroundView = items.isEmpty ? emptyLabel : nil
    }
}

private enum LibraryThumbnailLoader {
    static let side: CGFloat = 160

    static func thumbnail(isPhoto: Bool, url: URL) async -> UIImage? {
        if isPhoto {
            return await photo(url: url)
        }
        return await video(url: url)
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
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            guard let image = UIImage(contentsOfFile: path) else { return nil }
            return image.preparingThumbnail(of: size)
        }
        return await task.value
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
    private let url: URL
    private let imageView = UIImageView()

    init(name: String, url: URL) {
        self.url = url
        super.init(nibName: nil, bundle: nil)
        title = name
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
        let file = url
        Task { @MainActor [weak self] in
            let image = await LibraryThumbnailLoader.full(url: file)
            self?.imageView.image = image
        }
    }
}
