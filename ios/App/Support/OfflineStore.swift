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

    private var transfers: [String: OfflineTransfer] = [:]
    private var progress: [String: Double] = [:]
    private let base: URL
    private(set) var owner: String?
    private var scope: UUID = UUID()
    private var directory: URL?
    private var indexURL: URL?
    private var pendingURL: URL?
    private(set) var removalFailed = false
    private let log = Logger(subsystem: "com.soundsible.player", category: "offline")
    private var backgroundCompletion: (() -> Void)?
    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: OfflineSessionDelegate(store: self), delegateQueue: .main)
    }()

    private var restored = false

    private init() {
        base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        library = OfflineLibrary(byteBudget: Self.storedBudget)
        // The background session can reconnect before the app's first view starts.
        useConnection(KeychainTokenStore().load(), allowLegacy: true)
    }

    private var legacyMarker: URL { base.appendingPathComponent("offline-legacy-owner") }

    func retireUnclaimedLegacyCopies() {
        guard owner == nil, !FileManager.default.fileExists(atPath: legacyMarker.path) else { return }
        _ = recordLegacyOwner("retired")
    }

    private func recordLegacyOwner(_ owner: String) -> Bool {
        do {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            try owner.write(to: legacyMarker, atomically: true, encoding: .utf8)
            return true
        } catch {
            log.error("Could not record ownership of legacy downloads (error \((error as NSError).code))")
            return false
        }
    }

    func useConnection(_ connection: ServerConnection?, allowLegacy: Bool = false) {
        let next = connection.map(AppModel.credentialOwner(for:))
        guard next != owner else { return }
        if next == nil { cancelTasks(Set(transfers.keys)) }
        owner = next
        scope = UUID()
        restored = false
        library = OfflineLibrary(byteBudget: Self.storedBudget)
        transfers = [:]
        progress = [:]
        removalFailed = false
        directory = nil
        indexURL = nil
        pendingURL = nil
        guard let next else { return }

        var legacyOwner = try? String(contentsOf: legacyMarker, encoding: .utf8)
        if legacyOwner == nil, !FileManager.default.fileExists(atPath: legacyMarker.path) {
            let previous = UserDefaults.standard.string(forKey: "browse-cache-owner")
            // An explicit pairing in older builds retired the old browse cache,
            // but still wrote offline downloads into the legacy directory.
            let canClaim = allowLegacy && (previous == nil || previous == "retired" || previous == next)
            let claim = canClaim ? next : "retired"
            if recordLegacyOwner(claim) { legacyOwner = claim }
        }
        let root = legacyOwner == next
            ? base : base.appendingPathComponent("OfflineAccounts/\(next)", isDirectory: true)
        let audio = root.appendingPathComponent("Offline", isDirectory: true)
        directory = audio
        indexURL = root.appendingPathComponent("offline-index.json")
        pendingURL = root.appendingPathComponent("offline-pending.json")
        try? FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        let indexed = read([OfflineTrack].self, from: indexURL) ?? []
        let available = indexed.filter {
            $0.filename == URL(fileURLWithPath: $0.filename).lastPathComponent
                && FileManager.default.fileExists(atPath: audio.appendingPathComponent($0.filename).path)
        }
        library = OfflineLibrary(tracks: available, byteBudget: Self.storedBudget)
        transfers = read([String: OfflineTransfer].self, from: pendingURL) ?? [:]
        excludeFromBackup()
    }

    private func read<Value: Decodable>(_ type: Value.Type, from url: URL?) -> Value? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    // MARK: - Reading

    func localURL(for trackID: String) -> URL? {
        guard let directory, let filename = library.filename(for: trackID) else { return nil }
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

    struct TransferRow: Identifiable {
        let id: String
        let download: OfflineTransfer
        let progress: Double?
    }

    var transferRows: [TransferRow] {
        transfers.map { TransferRow(id: $0.key, download: $0.value, progress: progress[$0.key]) }
    }

    func isDownloading(_ collectionID: String?) -> Bool {
        guard let collectionID else { return false }
        return transfers.values.contains { $0.failed != true && $0.collections.contains(collectionID) }
    }

    func restoreDownloads() {
        guard !restored else { return }
        restored = true
        let known = Set(transfers.keys)
        let captured = scope
        session.getAllTasks { tasks in
            Task { @MainActor in
                guard self.scope == captured else { return }
                let attached = Set(tasks.compactMap(\.taskDescription))
                var reconciled = self.transfers
                OfflineTransfer.reconcile(&reconciled, known: known, attached: attached, library: self.library)
                if self.transfers != reconciled {
                    self.transfers = reconciled
                    _ = self.persistPending()
                }
                for task in tasks {
                    if let id = task.taskDescription, let transfer = self.transfers[id], transfer.failed != true {
                        if let downloadTask = task as? URLSessionDownloadTask {
                            self.updateProgress(downloadTask, written: task.countOfBytesReceived,
                                                expected: task.countOfBytesExpectedToReceive)
                        }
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
        guard owner == AppModel.credentialOwner(for: connection) else { return }
        for track in library.tracks.values where localURL(for: track.trackID) == nil {
            library.forget(track.trackID)
        }
        let missing = library.pin(collectionID: collectionID, items: items)
        persist()
        let previous = transfers
        var tasks: [URLSessionDownloadTask] = []
        var byTrack = Dictionary(transfers.map { ($0.value.trackID, $0.key) },
                                 uniquingKeysWith: { first, _ in first })
        for item in missing {
            guard let trackID = item.trackID ?? (item.kind == "track" ? item.id : nil),
                  let path = item.streamURL else { continue }
            let mediaPath = path.hasPrefix(MediaAccess.prefix)
                ? path : MediaAccess.prefix + "item:" + (item.itemID ?? trackID)
            let existing = byTrack[trackID]
            var collections = existing.flatMap { transfers[$0]?.collections } ?? []
            collections.insert(collectionID)
            if let existing, transfers[existing]?.failed != true {
                transfers[existing]?.collections = collections
                continue
            }
            let transfer = OfflineTransfer(trackID: trackID, itemID: item.itemID, mediaPath: mediaPath,
                                           title: item.title, artist: item.artist, collections: collections)
            if let task = prepare(transfer, replacing: existing, connection: connection),
               let id = task.taskDescription {
                byTrack[trackID] = id
                tasks.append(task)
            }
        }
        start(tasks, previous: previous)
        applyBudget()
    }

    func retry(_ id: String, connection: ServerConnection) {
        guard owner == AppModel.credentialOwner(for: connection),
              let transfer = transfers[id], transfer.failed == true else { return }
        let previous = transfers
        if let task = prepare(transfer, replacing: id, connection: connection) {
            start([task], previous: previous)
        }
    }

    private func prepare(
        _ transfer: OfflineTransfer, replacing previousID: String?, connection: ServerConnection
    ) -> URLSessionDownloadTask? {
        guard let path = transfer.mediaPath,
              let url = MediaAccess.stationURL(for: path, baseURL: connection.baseURL) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        let task = session.downloadTask(with: request)
        let id = UUID().uuidString
        task.taskDescription = id
        if let previousID { transfers.removeValue(forKey: previousID) }
        transfers[id] = transfer
        transfers[id]?.failed = nil
        return task
    }

    private func start(_ tasks: [URLSessionDownloadTask], previous: [String: OfflineTransfer]) {
        guard transfers != previous else { return }
        guard persistPending() else {
            transfers = previous
            tasks.forEach { $0.cancel() }
            return
        }
        tasks.forEach { $0.resume() }
    }

    func removeTransfer(_ id: String, owner: String) {
        guard self.owner == owner, let transfer = transfers[id],
              OfflineTransfer.permitsIndividualRemoval(owners: transfer.collections) else { return }
        transfers.removeValue(forKey: id)
        guard persistPending() else {
            transfers[id] = transfer
            removalFailed = true
            return
        }
        progress.removeValue(forKey: id)
        cancelTasks([id])
    }

    func removeTrack(_ selected: OfflineTrack, owner: String) {
        guard self.owner == owner, let directory, let track = library.tracks[selected.trackID],
              track.filename == selected.filename,
              OfflineTransfer.permitsIndividualRemoval(owners: track.pinnedBy) else { return }
        let url = directory.appendingPathComponent(track.filename)
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            library.forget(track.trackID)
            persist()
        } catch {
            removalFailed = true
        }
    }

    func acknowledgeRemovalFailure() { removalFailed = false }

    func migratePins(_ aliases: [(legacy: String, current: String)]) {
        var changed = false
        for (legacy, current) in aliases {
            if library.migratePin(from: legacy, to: current) { changed = true }
        }
        if changed { persist() }
        for (legacy, current) in aliases where legacy != current {
            for (id, var download) in transfers where download.collections.contains(legacy) {
                download.collections.remove(legacy)
                download.collections.insert(current)
                transfers[id] = download
            }
        }
        _ = persistPending()
    }

    func unpin(collectionID: String) {
        let previous = transfers
        var cancelled = Set<String>()
        for (id, var download) in transfers where download.collections.contains(collectionID) {
            if download.release(collectionID) {
                transfers.removeValue(forKey: id)
                cancelled.insert(id)
            } else {
                transfers[id] = download
            }
        }
        if transfers != previous, !persistPending() {
            transfers = previous
            removalFailed = true
            return
        }
        for id in cancelled { progress.removeValue(forKey: id) }
        cancelTasks(cancelled)

        let orphaned = library.unpin(collectionID: collectionID)
        for track in orphaned {
            guard let directory else { break }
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

    fileprivate func updateProgress(_ task: URLSessionDownloadTask, written: Int64, expected: Int64) {
        guard let id = task.taskDescription, let transfer = transfers[id], transfer.failed != true,
              expected > 0 else { return }
        progress[id] = min(1, Double(written) / Double(expected))
    }

    fileprivate func finishDownload(_ task: URLSessionDownloadTask, at temporary: URL) {
        guard let directory, let id = task.taskDescription, let download = transfers[id],
              let response = task.response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else { return }
        // An attempt marked interrupted during reattachment can still deliver its
        // file. Cancellation and retry remove its UUID, so those callbacks stop here.
        let ext = Self.fileExtension(for: response, fallback: "")
        let filename = "\(id).\(ext)"
        let destination = directory.appendingPathComponent(filename)
        let previous = library
        var movedFile = false
        do {
            if let stored = library.tracks[download.trackID], localURL(for: download.trackID) != nil {
                for collection in download.collections {
                    library.store(trackID: stored.trackID, itemID: stored.itemID, filename: stored.filename,
                                  byteSize: stored.byteSize, collectionID: collection)
                }
            } else {
                // A task can redeliver after termination between the move and index write.
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: temporary, to: destination)
                movedFile = true
                let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
                let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                guard size > 0 else { throw CocoaError(.fileReadCorruptFile) }
                library.forget(download.trackID)
                for collection in download.collections {
                    library.store(trackID: download.trackID, itemID: download.itemID, filename: filename,
                                  byteSize: size, collectionID: collection, title: download.title, artist: download.artist)
                }
            }
            guard persist() else { throw CocoaError(.fileWriteUnknown) }
            transfers.removeValue(forKey: id)
            progress.removeValue(forKey: id)
            _ = persistPending()
            applyBudget()
        } catch {
            library = previous
            if movedFile { try? FileManager.default.removeItem(at: destination) }
            log.error("Could not store offline audio (error \((error as NSError).code))")
        }
    }

    fileprivate func completeDownload(_ task: URLSessionTask, error: (any Error)?) {
        guard let id = task.taskDescription, transfers[id] != nil else { return }
        transfers[id]?.failed = true
        progress.removeValue(forKey: id)
        if let error { log.error("Offline transfer failed (error \((error as NSError).code))") }
        _ = persistPending()
    }

    private func persistPending() -> Bool {
        guard let pendingURL else { return false }
        do {
            try JSONEncoder().encode(transfers).write(to: pendingURL, options: .atomic)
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
        guard let directory else { return }
        let evicted = library.evictToFitBudget()
        for track in evicted {
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent(track.filename)
            )
        }
        if !evicted.isEmpty { persist() }
    }

    @discardableResult
    func discardPendingDownloads() -> Bool {
        guard !transfers.isEmpty else { return true }
        let previous = transfers
        transfers.removeAll()
        guard persistPending() else {
            transfers = previous
            removalFailed = true
            return false
        }
        progress.removeAll()
        cancelTasks(Set(previous.keys))
        return true
    }

    func removeEverything() {
        guard let directory, discardPendingDownloads() else { return }
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            excludeFromBackup()
        } catch {
            removalFailed = true
        }
        let remaining = library.tracks.values.filter { localURL(for: $0.trackID) != nil }
        library = OfflineLibrary(tracks: remaining, byteBudget: library.byteBudget)
        persist()
    }

    @discardableResult
    private func persist() -> Bool {
        guard let indexURL else { return false }
        do {
            try JSONEncoder().encode(Array(library.tracks.values)).write(to: indexURL, options: .atomic)
            return true
        } catch {
            log.error("Could not persist offline index (error \((error as NSError).code))")
            return false
        }
    }

    private func excludeFromBackup() {
        guard var url = directory else { return }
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

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        MainActor.assumeIsolated {
            store.updateProgress(downloadTask, written: totalBytesWritten, expected: totalBytesExpectedToWrite)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        MainActor.assumeIsolated { store.completeDownload(task, error: error) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated { store.finishBackgroundEvents() }
    }
}
