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
        directory.appendingPathComponent("\(name)_export.mov")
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
                includingPropertiesForKeys: [.creationDateKey]
            )) ?? []
            let media = contents
                .filter { ["mov", "heic"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !media.isEmpty else { return nil }
            let date = (try? directory.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return LibraryItem(
                name: name,
                directory: directory,
                kind: name.hasPrefix("IMG") ? .photo : .video,
                files: media,
                sidecar: contents.first { $0.pathExtension == "json" },
                date: date
            )
        }
        .sorted { $0.date > $1.date }
    }

    func delete(_ item: LibraryItem) {
        try? files.removeItem(at: item.directory)
        notify()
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

    /// Copies media into the photo library when the user allows adding. Returns false when it stays in the app only.
    static func saveToPhotos(_ urls: [URL], kind: RecordingKind, completion: @escaping @Sendable (Bool) -> Void) {
        guard !urls.isEmpty, AppEnvironment.savesToPhotos else {
            completion(false)
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                completion(false)
                return
            }
            PHPhotoLibrary.shared().performChanges {
                for url in urls {
                    let request = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = false
                    request.addResource(with: kind == .video ? .video : .photo, fileURL: url, options: options)
                }
            } completionHandler: { success, error in
                if let error {
                    Diagnostics.shared.log("photos", "save failed: \(error.localizedDescription)")
                }
                completion(success)
            }
        }
    }
}
