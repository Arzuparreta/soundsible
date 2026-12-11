import Foundation
import os
import SoundsibleCore

/// Holds downloaded audio on the phone and the bookkeeping that goes with it.
///
/// `OfflineLibrary` in the kit decides *what* should be here and what has to go;
/// this type is the part that touches the disk, which is why the policy is
/// tested on Linux and this is kept as thin as it can be.
@MainActor
@Observable
final class OfflineStore {
    private(set) var library: OfflineLibrary
    static let shared = OfflineStore()
    static let sessionIdentifier = "com.soundsible.player.offline"

    private struct Download: Codable {
        let trackID: String
        let itemID: String?
        var collections: Set<String>
    }

    private var pending: [String: Download]
    private let directory: URL
    private let indexURL: URL
    private let pendingURL: URL
    private let log = Logger(subsystem: "com.soundsible.player", category: "offline")
    private var backgroundCompletion: (() -> Void)?
    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: OfflineSessionDelegate(store: self), delegateQueue: .main)
    }()

    private var restored = false

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("Offline", isDirectory: true)
        indexURL = base.appendingPathComponent("offline-index.json")
        pendingURL = base.appendingPathComponent("offline-pending.json")
        pending = (try? JSONDecoder().decode([String: Download].self, from: Data(contentsOf: pendingURL))) ?? [:]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([OfflineTrack].self, from: data) {
            library = OfflineLibrary(tracks: decoded, byteBudget: Self.storedBudget)
        } else {
            library = OfflineLibrary(byteBudget: Self.storedBudget)
        }
        // The application support directory is backed up by default, and a music
        // cache in an iCloud backup is both slow and pointless.
        excludeFromBackup()
    }

    // MARK: - Reading

    func localURL(for trackID: String) -> URL? {
        guard let filename = library.filename(for: trackID) else { return nil }
        let url = directory.appendingPathComponent(filename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func heldTrackID(for item: CarItem) -> String? {
        guard let source = library.heldTrackID(for: item), localURL(for: source) != nil else { return nil }
        return source
    }

    func isAvailableOffline(_ item: CarItem) -> Bool { heldTrackID(for: item) != nil }

    func isAvailableOffline(_ trackID: String) -> Bool {
        localURL(for: trackID) != nil
    }

    var usedBytes: Int64 { library.usedBytes }

    var byteBudget: Int64? {
        get { library.byteBudget }
        set {
            library.byteBudget = newValue
            UserDefaults.standard.set(newValue ?? 0, forKey: Self.budgetKey)
            applyBudget()
        }
    }

    // MARK: - Downloading

    func isDownloading(_ collectionID: String?) -> Bool {
        guard let collectionID else { return false }
        return pending.values.contains { $0.collections.contains(collectionID) }
    }

    func restoreDownloads() {
        guard !restored else { return }
        restored = true
        let known = Set(pending.keys)
        session.getAllTasks { tasks in
            // Resume tasks saved just before termination, and cancel any
            // orphaned tasks left behind by a clear or an unpair.
            Task { @MainActor in
                let attached = Set(tasks.compactMap(\.taskDescription))
                for id in known.subtracting(attached) {
                    self.pending.removeValue(forKey: id)
                }
                _ = self.persistPending()
                for task in tasks {
                    if let id = task.taskDescription, self.pending[id] != nil {
                        if task.state == .suspended { task.resume() }
                    } else {
                        task.cancel()
                    }
                }
            }
        }
    }

    func handleBackgroundEvents(_ completion: @escaping () -> Void) {
        backgroundCompletion = completion
        restoreDownloads()
    }

    fileprivate func finishBackgroundEvents() {
        let completion = backgroundCompletion
        backgroundCompletion = nil
        completion?()
    }

    /// Enqueue the entire collection while the app is active. The system can
    /// finish every task after suspension without waking us to queue the next.
    func pin(collectionID: String, items: [CarItem], connection: ServerConnection) {
        let missing = library.pin(collectionID: collectionID, items: items)
        persist()
        let previous = pending
        var tasks: [URLSessionDownloadTask] = []
        var byTrack = Dictionary(pending.map { ($0.value.trackID, $0.key) }, uniquingKeysWith: { first, _ in first })
        for item in missing {
            guard let trackID = item.trackID ?? (item.kind == "track" ? item.id : nil),
                  let path = item.streamURL,
                  let url = MediaAccess.stationURL(
                    for: path.hasPrefix(MediaAccess.prefix) ? path : MediaAccess.prefix + "item:" + (item.itemID ?? trackID),
                    baseURL: connection.baseURL
                  )
            else { continue }
            if let id = byTrack[trackID] {
                pending[id]?.collections.insert(collectionID)
                continue
            }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
            let task = session.downloadTask(with: request)
            let id = UUID().uuidString
            task.taskDescription = id
            byTrack[trackID] = id
            pending[id] = Download(trackID: trackID, itemID: item.itemID, collections: [collectionID])
            tasks.append(task)
        }
        guard persistPending() else {
            pending = previous
            tasks.forEach { $0.cancel() }
            return
        }
        tasks.forEach { $0.resume() }
        applyBudget()
    }

    func migratePins(_ aliases: [(legacy: String, current: String)]) {
        var changed = false
        for (legacy, current) in aliases {
            if library.migratePin(from: legacy, to: current) { changed = true }
        }
        if changed { persist() }
        for (legacy, current) in aliases where legacy != current {
            for (id, var download) in pending where download.collections.contains(legacy) {
                download.collections.remove(legacy)
                download.collections.insert(current)
                pending[id] = download
            }
        }
        _ = persistPending()
    }

    func unpin(collectionID: String) {
        var cancelled = Set<String>()
        for (id, var download) in pending where download.collections.contains(collectionID) {
            download.collections.remove(collectionID)
            if download.collections.isEmpty {
                pending.removeValue(forKey: id)
                cancelled.insert(id)
            } else {
                pending[id] = download
            }
        }
        _ = persistPending()
        cancelTasks(cancelled)

        let orphaned = library.unpin(collectionID: collectionID)
        for track in orphaned {
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent(track.filename)
            )
        }
        persist()
    }

    func markPlayed(_ trackID: String) {
        library.markPlayed(trackID)
        persist()
    }

    fileprivate func finishDownload(_ task: URLSessionDownloadTask, at temporary: URL) {
        guard let id = task.taskDescription, let download = pending[id],
              let response = task.response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else { return }
        // AVFoundation picks a parser from the extension when reading from disk.
        let ext = Self.fileExtension(for: response, fallback: "")
        let filename = "\(id).\(ext)"
        let destination = directory.appendingPathComponent(filename)
        do {
            if let stored = library.tracks[download.trackID], localURL(for: download.trackID) != nil {
                for collection in download.collections {
                    library.store(trackID: stored.trackID, itemID: stored.itemID, filename: stored.filename,
                                  byteSize: stored.byteSize, collectionID: collection)
                }
                persist()
                return
            }
            // The same task may redeliver after termination between the move
            // and the index write.
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: temporary, to: destination)
            let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            for collection in download.collections {
                library.store(trackID: download.trackID, itemID: download.itemID, filename: filename,
                              byteSize: size, collectionID: collection)
            }
            persist()
            applyBudget()
        } catch {
            try? FileManager.default.removeItem(at: destination)
            log.error("Could not store offline audio (error \((error as NSError).code))")
        }
    }

    fileprivate func completeDownload(_ task: URLSessionTask, error: (any Error)?) {
        guard let id = task.taskDescription, pending.removeValue(forKey: id) != nil else { return }
        if let error { log.error("Offline transfer failed (error \((error as NSError).code))") }
        _ = persistPending()
    }

    private func persistPending() -> Bool {
        do {
            try JSONEncoder().encode(pending).write(to: pendingURL, options: .atomic)
            return true
        } catch {
            log.error("Could not persist offline transfers (error \((error as NSError).code))")
            return false
        }
    }

    private func cancelTasks(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        session.getAllTasks { tasks in
            for task in tasks where task.taskDescription.map(ids.contains) == true {
                task.cancel()
            }
        }
    }

    // MARK: - Housekeeping

    private func applyBudget() {
        let evicted = library.evictToFitBudget()
        for track in evicted {
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent(track.filename)
            )
        }
        if !evicted.isEmpty { persist() }
    }

    func discardPendingDownloads() {
        let ids = Set(pending.keys)
        pending.removeAll()
        _ = persistPending()
        cancelTasks(ids)
    }

    func removeEverything() {
        discardPendingDownloads()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        library = OfflineLibrary(byteBudget: library.byteBudget)
        persist()
    }

    private func persist() {
        let tracks = Array(library.tracks.values)
        guard let data = try? JSONEncoder().encode(tracks) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private func excludeFromBackup() {
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    private static let budgetKey = "com.soundsible.player.offline-budget"

    private static var storedBudget: Int64? {
        let stored = UserDefaults.standard.object(forKey: budgetKey) as? Int64 ?? 0
        return stored > 0 ? stored : nil
    }

    static func fileExtension(for response: HTTPURLResponse, fallback: String) -> String {
        let mime = (response.value(forHTTPHeaderField: "Content-Type") ?? "")
            .split(separator: ";")
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        switch mime {
        case "audio/mpeg": return "mp3"
        case "audio/mp4", "audio/x-m4a": return "m4a"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/ogg": return "ogg"
        default: return fallback.isEmpty ? "mp3" : fallback
        }
    }
}

@MainActor
private final class OfflineSessionDelegate: NSObject, URLSessionDownloadDelegate {
    private let store: OfflineStore

    init(store: OfflineStore) {
        self.store = store
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // The session uses OperationQueue.main. Move the temporary file
        // synchronously, before Foundation removes it on return.
        MainActor.assumeIsolated { store.finishDownload(downloadTask, at: location) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        MainActor.assumeIsolated { store.completeDownload(task, error: error) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated { store.finishBackgroundEvents() }
    }
}
