import Foundation
import os
import SoundsibleCore

// Transfers: pinning, the background session, progress and completion. The stored state
// lives in `OfflineStore` (internal, not private) so this extension can drive it.
extension OfflineStore {
    // MARK: - Downloading

    enum TrackDownloadStatus: Equatable {
        case notDownloaded
        case downloading(Double?)
        case failed(String)
        case downloaded
    }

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

    static func resolvedTrackID(for item: PlayableItem, stationFileID: String? = nil) -> String? {
        OfflineLibrary.resolvedTrackID(for: item, stationFileID: stationFileID)
    }

    static func resolvedMediaPath(for item: PlayableItem) -> String? {
        if let path = item.streamURL, !path.isEmpty {
            if path.hasPrefix(MediaAccess.prefix) { return path }
            if let trackID = resolvedTrackID(for: item) {
                return MediaAccess.prefix + "item:" + (item.itemID.flatMap { $0.isEmpty ? nil : $0 } ?? trackID)
            }
        }
        if let radioRef = item.radioRef, !radioRef.isEmpty {
            return MediaAccess.prefix + radioRef
        }
        if let trackID = item.trackID, !trackID.isEmpty {
            return MediaAccess.prefix + "file:" + trackID
        }
        return nil
    }

    static func canPinSingleTrack(_ item: PlayableItem, stationFileID: String? = nil) -> Bool {
        item.isPlayable
            && trackPinID(for: item, stationFileID: stationFileID) != nil
            && resolvedMediaPath(for: item) != nil
    }

    static func trackPinID(for item: PlayableItem, stationFileID: String? = nil) -> String? {
        guard let trackID = resolvedTrackID(for: item, stationFileID: stationFileID) else { return nil }
        return "track:\(trackID)"
    }

    func trackStatus(for item: PlayableItem, stationFileID: String? = nil) -> TrackDownloadStatus {
        let trackID = Self.resolvedTrackID(for: item, stationFileID: stationFileID)
        if isAvailableOffline(item) || trackID.map({ isAvailableOffline($0) }) == true {
            return .downloaded
        }
        let itemID = item.itemID.flatMap { $0.isEmpty ? nil : $0 }
        var failedID: String?
        for (id, transfer) in transfers {
            let matchesTrack = trackID.map { transfer.trackID == $0 } ?? false
            let matchesItem = itemID.map { transfer.itemID == $0 } ?? false
            guard matchesTrack || matchesItem else { continue }
            if transfer.failed == true {
                failedID = failedID ?? id
            } else {
                return .downloading(progress[id])
            }
        }
        if let pinID = Self.trackPinID(for: item, stationFileID: stationFileID),
           preparingPinIDs.contains(pinID) {
            return .downloading(nil)
        }
        if let failedID { return .failed(failedID) }
        return .notDownloaded
    }

    func pinTrack(_ item: PlayableItem, stationFileID: String? = nil, connection: ServerConnection) {
        guard let trackID = Self.resolvedTrackID(for: item, stationFileID: stationFileID),
              let pinID = Self.trackPinID(for: item, stationFileID: stationFileID) else { return }
        let mediaPath = Self.resolvedMediaPath(for: item)
        let target: PlayableItem
        if item.trackID == trackID && item.streamURL == mediaPath {
            target = item
        } else {
            // Preserve the resolved track ID and media path when a page card omits them.
            target = PlayableItem(
                id: item.id,
                kind: item.kind,
                trackID: trackID,
                itemID: item.itemID,
                title: item.title,
                subtitle: item.subtitle,
                artist: item.artist,
                album: item.album,
                albumArtist: item.albumArtist,
                durationSec: item.durationSec,
                artworkURL: item.artworkURL,
                streamURL: mediaPath ?? item.streamURL,
                collectionKeys: item.collectionKeys,
                loudnessLufs: item.loudnessLufs,
                loudnessPeakDbtp: item.loudnessPeakDbtp,
                podcastProgressKeys: item.podcastProgressKeys,
                listeningEvidence: item.listeningEvidence,
                trackShareCapsule: item.trackShareCapsule,
                isBrowsable: item.isBrowsable,
                isPlayable: item.isPlayable
            )
        }
        pin(collectionID: pinID, items: [target], connection: connection)
    }

    /// Removes or cancels the offline download for a single track, regardless
    /// of which collections pinned it.
    func removeDownload(for item: PlayableItem, stationFileID: String? = nil) {
        let trackID = Self.resolvedTrackID(for: item, stationFileID: stationFileID)
        let heldID = heldTrackID(for: item) ?? trackID
        let itemID = item.itemID.flatMap { $0.isEmpty ? nil : $0 }
        if let pinID = Self.trackPinID(for: item, stationFileID: stationFileID) {
            preparingPinIDs.remove(pinID)
        }

        let previous = transfers
        var cancelled = Set<String>()
        for (id, transfer) in transfers {
            let matchesTrack = trackID.map { transfer.trackID == $0 } ?? false
            let matchesHeld = heldID.map { transfer.trackID == $0 } ?? false
            let matchesItem = itemID.map { transfer.itemID == $0 } ?? false
            if matchesTrack || matchesHeld || matchesItem {
                transfers.removeValue(forKey: id)
                cancelled.insert(id)
            }
        }
        if transfers != previous, !persistPending() {
            transfers = previous
            removalFailed = true
            return
        }
        for id in cancelled { progress.removeValue(forKey: id) }
        cancelTasks(cancelled)

        var idsToForget = Set<String>()
        if let heldID, library.tracks[heldID] != nil { idsToForget.insert(heldID) }
        if let trackID, library.tracks[trackID] != nil { idsToForget.insert(trackID) }
        if let itemID {
            for (id, track) in library.tracks where track.itemID == itemID {
                idsToForget.insert(id)
            }
        }
        guard !idsToForget.isEmpty else { return }
        let previousLibrary = library
        for id in idsToForget {
            guard let track = library.tracks[id] else { continue }
            if let directory {
                let url = directory.appendingPathComponent(track.filename)
                if FileManager.default.fileExists(atPath: url.path) {
                    do {
                        try FileManager.default.removeItem(at: url)
                    } catch {
                        library = previousLibrary
                        removalFailed = true
                        return
                    }
                }
            }
            library.forget(id)
        }
        persist()
    }

    func removeDownloads(for items: [PlayableItem], collectionID: String? = nil) {
        if let collectionID {
            unpin(collectionID: collectionID)
        }
        for item in items {
            removeDownload(for: item)
        }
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

    func finishBackgroundEvents() {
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
            guard let trackID = OfflineLibrary.resolvedTrackID(for: item),
                  let mediaPath = Self.resolvedMediaPath(for: item) else { continue }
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

    func updateProgress(_ task: URLSessionDownloadTask, written: Int64, expected: Int64) {
        guard let id = task.taskDescription, let transfer = transfers[id], transfer.failed != true,
              expected > 0 else { return }
        progress[id] = min(1, Double(written) / Double(expected))
    }

    func finishDownload(_ task: URLSessionDownloadTask, at temporary: URL) {
        guard let id = task.taskDescription, let download = transfers[id] else {
            try? FileManager.default.removeItem(at: temporary)
            return
        }
        guard let response = task.response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode),
              Self.isAudioResponse(response),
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

    func completeDownload(_ task: URLSessionTask, error: (any Error)?) {
        guard let id = task.taskDescription, transfers[id] != nil else { return }
        if error != nil || (task.response as? HTTPURLResponse).map({ !(200..<300).contains($0.statusCode) }) == true {
            transfers[id]?.failed = true
            progress.removeValue(forKey: id)
            if let error { Log.offline.error("Offline transfer failed (error \((error as NSError).code))") }
            _ = persistPending()
        }
    }

    func persistPending() -> Bool {
        guard let pendingURL else { return false }
        do {
            try JSONEncoder().encode(transfers).write(to: pendingURL, options: .atomic)
            return true
        } catch {
            Log.offline.error("Could not persist offline transfers (error \((error as NSError).code))")
            return false
        }
    }

    func cancelTasks(_ ids: Set<String>) {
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

    nonisolated static func cancelSessionTasks(_ session: URLSession, matching ids: Set<String>) {
        session.getAllTasks { tasks in
            for task in tasks where task.taskDescription.map(ids.contains) == true {
                task.cancel()
            }
        }
    }
}
