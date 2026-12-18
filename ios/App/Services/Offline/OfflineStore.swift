import Foundation
import os
import SoundsibleCore

/// Holds downloaded audio on the phone and the bookkeeping that goes with it.
///
/// `OfflineLibrary` in `SoundsibleCore` decides *what* should be kept and evicted;
/// this class owns disk I/O and the background `URLSession`.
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
    private var backgroundCompletion: (() -> Void)?
    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: OfflineSessionDelegate(store: self), delegateQueue: .main)
    }()

    private var restored = false
    private var mediaAccess: MediaAccess?

    private init() {
        base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        library = OfflineLibrary(byteBudget: Self.storedBudget(for: nil))
        useConnection(KeychainTokenStore.shared.load(), allowLegacy: true)
    }

    func updateMediaAccess(_ access: MediaAccess?) {
        mediaAccess = access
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
            Log.offline.error("Could not record ownership of legacy downloads (error \((error as NSError).code))")
            return false
        }
    }

    /// Preserves downloaded audio and per-owner budget across an in-place credential
    /// rotation (for example after `changePassword`) on the same station.
    func migrateOwner(from previous: ServerConnection, to next: ServerConnection) {
        let oldOwner = CredentialHash.owner(for: previous)
        let newOwner = CredentialHash.owner(for: next)
        guard oldOwner != newOwner else { return }

        let defaults = UserDefaults.standard
        let oldBudgetKey = Self.budgetKey(for: oldOwner)
        let newBudgetKey = Self.budgetKey(for: newOwner)
        if defaults.object(forKey: newBudgetKey) == nil,
           let oldBudget = defaults.object(forKey: oldBudgetKey) {
            defaults.set(oldBudget, forKey: newBudgetKey)
        }

        if let legacyOwner = try? String(contentsOf: legacyMarker, encoding: .utf8),
           legacyOwner == oldOwner {
            _ = recordLegacyOwner(newOwner)
        } else {
            let oldDir = base.appendingPathComponent("OfflineAccounts/\(oldOwner)", isDirectory: true)
            let newDir = base.appendingPathComponent("OfflineAccounts/\(newOwner)", isDirectory: true)
            let fm = FileManager.default
            if fm.fileExists(atPath: oldDir.path), !fm.fileExists(atPath: newDir.path) {
                try? fm.createDirectory(at: newDir.deletingLastPathComponent(), withIntermediateDirectories: true)
                do {
                    try fm.moveItem(at: oldDir, to: newDir)
                } catch {
                    Log.offline.error("Could not migrate offline directory: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        useConnection(next)
    }

    func useConnection(_ connection: ServerConnection?, allowLegacy: Bool = false) {
        let next = connection.map(CredentialHash.owner(for:))
        guard next != owner else { return }
        if next == nil {
            mediaAccess = nil
            cancelTasks(Set(transfers.keys))
        }
        owner = next
        scope = UUID()
        restored = false
        let budget = Self.storedBudget(for: next)
        library = OfflineLibrary(byteBudget: budget)
        transfers = [:]
        progress = [:]
        removalFailed = false
        directory = nil
        indexURL = nil
        pendingURL = nil
        guard let next else { return }

        var legacyOwner = try? String(contentsOf: legacyMarker, encoding: .utf8)
        if legacyOwner == nil, !FileManager.default.fileExists(atPath: legacyMarker.path) {
            let previous = UserDefaults.standard.string(forKey: PreferenceKeys.browseCacheOwner)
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
        do {
            try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        } catch {
            Log.offline.error("Could not create offline directory: \(error.localizedDescription, privacy: .public)")
        }
        let indexed = read([OfflineTrack].self, from: indexURL) ?? []
        let available = indexed.filter {
            $0.filename == URL(fileURLWithPath: $0.filename).lastPathComponent
                && FileManager.default.fileExists(atPath: audio.appendingPathComponent($0.filename).path)
        }
        library = OfflineLibrary(tracks: available, byteBudget: budget)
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

    func heldTrackID(for item: PlayableItem) -> String? {
        guard let source = library.heldTrackID(for: item), localURL(for: source) != nil else { return nil }
        return source
    }

    func isAvailableOffline(_ item: PlayableItem) -> Bool { heldTrackID(for: item) != nil }

    func isAvailableOffline(_ trackID: String) -> Bool {
        localURL(for: trackID) != nil
    }

    var usedBytes: Int64 { library.usedBytes }

    var byteBudget: Int64? {
        get { library.byteBudget }
        set {
            library.byteBudget = newValue
            if let owner {
                UserDefaults.standard.set(newValue ?? 0, forKey: Self.budgetKey(for: owner))
            } else {
                UserDefaults.standard.set(newValue ?? 0, forKey: Self.legacyBudgetKey)
            }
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
        let session = self.session
        Task { [weak self] in
            let tasks = await Self.fetchAllTasks(from: session)
            guard let self, self.scope == captured else { return }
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
                        self.updateProgress(
                            downloadTask,
                            written: task.countOfBytesReceived,
                            expected: task.countOfBytesExpectedToReceive
                        )
                    }
                    if task.state == .suspended { task.resume() }
                } else {
                    task.cancel()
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

    func pin(collectionID: String, items: [PlayableItem], connection: ServerConnection) {
        guard owner == CredentialHash.owner(for: connection) else { return }
        for track in library.tracks.values where localURL(for: track.trackID) == nil {
            library.forget(track.trackID)
        }
        let missing = library.pin(collectionID: collectionID, items: items)
        persist()
        let previous = transfers
        var tasks: [URLSessionDownloadTask] = []
        var byTrack = Dictionary(
            transfers.map { ($0.value.trackID, $0.key) },
            uniquingKeysWith: { first, _ in first }
        )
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
            let transfer = OfflineTransfer(
                trackID: trackID,
                itemID: item.itemID,
                mediaPath: mediaPath,
                title: item.title,
                artist: item.artist,
                collections: collections
            )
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
        guard owner == CredentialHash.owner(for: connection),
              let transfer = transfers[id], transfer.failed == true else { return }
        let previous = transfers
        if let task = prepare(transfer, replacing: id, connection: connection) {
            start([task], previous: previous)
        }
    }

    private func prepare(
        _ transfer: OfflineTransfer, replacing previousID: String?, connection: ServerConnection
    ) -> URLSessionDownloadTask? {
        guard let path = transfer.mediaPath else { return nil }
        let scopedURL = mediaAccess?.url(for: path)
        guard let url = scopedURL ?? MediaAccess.stationURL(for: path, baseURL: connection.baseURL) else { return nil }
        var request = URLRequest(url: url)
        if scopedURL == nil && MediaAccess.isSameOrigin(url, as: connection.baseURL) {
            request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        }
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
        guard let id = task.taskDescription, let download = transfers[id] else {
            try? FileManager.default.removeItem(at: temporary)
            return
        }
        guard let response = task.response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode),
              let directory else {
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? -1
            try? FileManager.default.removeItem(at: temporary)
            transfers[id]?.failed = true
            progress.removeValue(forKey: id)
            _ = persistPending()
            Log.offline.error("Offline download rejected with HTTP \(status, privacy: .public)")
            return
        }

        let ext = Self.fileExtension(for: response, fallback: "")
        let filename = "\(id).\(ext)"
        let destination = directory.appendingPathComponent(filename)
        let previous = library
        var movedFile = false
        do {
            if let stored = library.tracks[download.trackID], localURL(for: download.trackID) != nil {
                try? FileManager.default.removeItem(at: temporary)
                for collection in download.collections {
                    library.store(
                        trackID: stored.trackID,
                        itemID: stored.itemID,
                        filename: stored.filename,
                        byteSize: stored.byteSize,
                        collectionID: collection
                    )
                }
            } else {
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
                    library.store(
                        trackID: download.trackID,
                        itemID: download.itemID,
                        filename: filename,
                        byteSize: size,
                        collectionID: collection,
                        title: download.title,
                        artist: download.artist
                    )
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
            transfers[id]?.failed = true
            progress.removeValue(forKey: id)
            _ = persistPending()
            Log.offline.error("Could not store offline audio (error \((error as NSError).code))")
        }
    }

    fileprivate func completeDownload(_ task: URLSessionTask, error: (any Error)?) {
        guard let id = task.taskDescription, transfers[id] != nil else { return }
        if error != nil || (task.response as? HTTPURLResponse).map({ !(200..<300).contains($0.statusCode) }) == true {
            transfers[id]?.failed = true
            progress.removeValue(forKey: id)
            if let error { Log.offline.error("Offline transfer failed (error \((error as NSError).code))") }
            _ = persistPending()
        }
    }

    private func persistPending() -> Bool {
        guard let pendingURL else { return false }
        do {
            try JSONEncoder().encode(transfers).write(to: pendingURL, options: .atomic)
            return true
        } catch {
            Log.offline.error("Could not persist offline transfers (error \((error as NSError).code))")
            return false
        }
    }

    private func cancelTasks(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        Self.cancelSessionTasks(session, matching: ids)
    }

    nonisolated private static func fetchAllTasks(from session: URLSession) async -> [URLSessionTask] {
        await withCheckedContinuation { continuation in
            session.getAllTasks { tasks in
                continuation.resume(returning: tasks)
            }
        }
    }

    nonisolated private static func cancelSessionTasks(_ session: URLSession, matching ids: Set<String>) {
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
            Log.offline.error("Could not persist offline index (error \((error as NSError).code))")
            return false
        }
    }

    private func excludeFromBackup() {
        guard var url = directory else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    private static let legacyBudgetKey = PreferenceKeys.legacyOfflineBudget

    private static func budgetKey(for owner: String) -> String {
        PreferenceKeys.offlineBudget(owner: owner)
    }

    private static func storedBudget(for owner: String?) -> Int64? {
        let defaults = UserDefaults.standard
        if let owner {
            let key = budgetKey(for: owner)
            if let existing = defaults.object(forKey: key) as? Int64 {
                return existing > 0 ? existing : nil
            }
            if let legacy = defaults.object(forKey: legacyBudgetKey) as? Int64, legacy > 0 {
                defaults.set(legacy, forKey: key)
                return legacy
            }
            return nil
        }
        let stored = defaults.object(forKey: legacyBudgetKey) as? Int64 ?? 0
        return stored > 0 ? stored : nil
    }

    static func fileExtension(for response: HTTPURLResponse, fallback: String) -> String {
        let mime = (response.value(forHTTPHeaderField: "Content-Type") ?? "")
            .split(separator: ";")
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        switch mime {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/mp4", "audio/x-m4a": return "m4a"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/ogg": return "ogg"
        case "audio/aac", "audio/x-aac": return "aac"
        case "audio/webm": return "webm"
        case "audio/opus": return "opus"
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

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        MainActor.assumeIsolated { store.finishDownload(downloadTask, at: location) }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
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
