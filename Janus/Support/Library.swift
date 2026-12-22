import CoreLocation
import Foundation
import JanusKit
import Photos

struct LibraryItem: Hashable {
    var name: String
    var directory: URL
    var kind: RecordingKind
    var files: [URL]
    var sidecar: URL?
    var date: Date
    /// When the sidecar last changed: an edit in the editor changes the picture of the recording.
    var revision: Date?

    var isTwoFile: Bool {
        sidecar != nil
    }

    /// One camera shown twice, saved without its small picture: an export adds it.
    var isCleanFile: Bool {
        isTwoFile && files.count(where: { !$0.lastPathComponent.contains("_export") }) == 1
    }

    var primaryFile: URL? {
        files.first { !$0.lastPathComponent.contains("_front") && !$0.lastPathComponent.contains("_export") } ?? files
            .first
    }

    var exportURL: URL {
        directory.appendingPathComponent("\(name)_export.\(kind == .photo ? "heic" : "mov")")
    }

    var isExported: Bool {
        FileManager.default.fileExists(atPath: exportURL.path)
    }
}

/// The items a recording added to Photos, one identifier per line in a hidden file of its folder: deleting the
/// recording can delete them too.
enum PhotosLinks {
    static let fileName = ".photos"

    static func identifiers(in directory: URL) -> [String] {
        let url = directory.appendingPathComponent(fileName)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    static func add(_ added: [String], to directory: URL) {
        guard !added.isEmpty, FileManager.default.fileExists(atPath: directory.path) else { return }
        let known = identifiers(in: directory)
        let all = known + added.filter { !known.contains($0) }
        let url = directory.appendingPathComponent(fileName)
        try? (all.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

private final class CreatedAssets: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    var identifiers: [String] {
        lock.withLock { stored }
    }

    func add(_ identifier: String) {
        lock.withLock { stored.append(identifier) }
    }
}

/// Recordings live in Documents/Recordings/<name>/, one folder per recording.
final class Library: @unchecked Sendable {
    static let shared = Library()
    static let didChange = Notification.Name("ch.orellbuehler.janus.libraryDidChange")

    let root: URL
    private let files = FileManager.default

    init(root: URL? = nil) {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.root = root ?? documents.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    func newDirectory(kind: RecordingKind) throws -> (name: String, url: URL) {
        let existing = (try? files.contentsOfDirectory(atPath: root.path)) ?? []
        let name = RecordingName.base(kind: kind, number: RecordingName.next(existing: existing))
        let url = root.appendingPathComponent(name, isDirectory: true)
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        return (name, url)
    }

    func items() -> [LibraryItem] {
        let names = (try? files.contentsOfDirectory(atPath: root.path)) ?? []
        return names.compactMap { name -> LibraryItem? in
            let directory = root.appendingPathComponent(name, isDirectory: true)
            let contents = (try? files.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey]
            )) ?? []
            let media = contents
                .filter { ["mov", "heic"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !media.isEmpty else { return nil }
            let date = (try? directory.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let sidecar = contents.first { $0.pathExtension == "json" }
            let revision = try? sidecar?.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return LibraryItem(
                name: name,
                directory: directory,
                kind: name.hasPrefix("IMG") ? .photo : .video,
                files: media,
                sidecar: sidecar,
                date: date,
                revision: revision
            )
        }
        .sorted { $0.date > $1.date }
    }

    /// The setting is on, and access to the photo library was not taken away since.
    static var deletesFromPhotos: Bool {
        guard SettingsStore.shared.settings.deleteFromPhotos else { return false }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status != .denied && status != .restricted
    }

    /// Removes the recording, and with the setting on, what it added to Photos: iOS asks before that goes.
    func delete(_ item: LibraryItem) {
        let linked = PhotosLinks.identifiers(in: item.directory)
        try? files.removeItem(at: item.directory)
        notify()
        if Library.deletesFromPhotos, !linked.isEmpty, AppEnvironment.savesToPhotos {
            Library.deleteFromPhotos(linked)
        }
    }

    private static func deleteFromPhotos(_ identifiers: [String]) {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            guard status == .authorized || status == .limited else {
                Diagnostics.shared.log("photos", "delete skipped: no access")
                return
            }
            PHPhotoLibrary.shared().performChanges {
                let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
                PHAssetChangeRequest.deleteAssets(assets)
            } completionHandler: { success, error in
                if let error {
                    Diagnostics.shared.log("photos", "delete failed: \(error.localizedDescription)")
                } else {
                    Diagnostics.shared.log("photos", "deleted \(identifiers.count) item(s): \(success)")
                }
            }
        }
    }

    func removeIfEmpty(_ directory: URL) {
        let contents = (try? files.contentsOfDirectory(atPath: directory.path)) ?? []
        if contents.isEmpty {
            try? files.removeItem(at: directory)
        }
    }

    func notify() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Library.didChange, object: nil)
        }
    }

    static var freeBytes: Int64 {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? .max
    }

    /// Copies media into the photo library when the user allows adding, and notes what it added in `directory`.
    /// Returns false when it stays in the app only.
    static func saveToPhotos(
        _ urls: [URL],
        kind: RecordingKind,
        directory: URL? = nil,
        location: Position? = nil,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        guard !urls.isEmpty, AppEnvironment.savesToPhotos else {
            completion(false)
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                completion(false)
                return
            }
            let created = CreatedAssets()
            PHPhotoLibrary.shared().performChanges {
                for url in urls {
                    let request = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = false
                    request.addResource(with: kind == .video ? .video : .photo, fileURL: url, options: options)
                    request.location = location?.location
                    if let identifier = request.placeholderForCreatedAsset?.localIdentifier {
                        created.add(identifier)
                    }
                }
            } completionHandler: { success, error in
                if let error {
                    Diagnostics.shared.log("photos", "save failed: \(error.localizedDescription)")
                }
                if success, let directory {
                    PhotosLinks.add(created.identifiers, to: directory)
                }
                completion(success)
            }
        }
    }
}
