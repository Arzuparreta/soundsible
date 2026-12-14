import Foundation
import SoundsibleContract

extension SoundsibleClient {
    public func editTrackMetadata(
        _ title: String,
        artist: String,
        album: String,
        albumArtist: String?,
        ref: Ref,
        using station: ServerConnection
    ) async throws {
        let body = try encoder.encode([
            "title": title,
            "artist": artist,
            "album": album,
            "album_artist": albumArtist,
        ])
        try await writeTrackMetadata("metadata", ref: ref, body: body, using: station)
    }

    public func uploadTrackArtwork(_ image: Data, ref: Ref, using station: ServerConnection) async throws {
        var form = MultipartFormData()
        form.addFile(name: "file", filename: "cover.jpg", mimeType: "image/jpeg", data: image)
        try await writeTrackMetadata("cover", ref: ref, body: form.finalize(), contentType: form.contentType, using: station)
    }

    public func removeTrackArtwork(ref: Ref, using station: ServerConnection) async throws {
        try await writeTrackMetadata("cover/none", ref: ref, body: nil, using: station)
    }

    private func writeTrackMetadata(
        _ operation: String,
        ref: Ref,
        body: Data?,
        contentType: String = "application/json",
        using station: ServerConnection
    ) async throws {
        guard ref.hasPrefix("file:"),
              let encoded = ref.addingPercentEncoding(withAllowedCharacters: .soundsibleRefSegment),
              station == connection else { throw CancellationError() }
        let (data, _) = try await perform(
            "POST",
            "/api/v1/library/files/\(encoded)/\(operation)",
            body: body,
            contentType: contentType,
            using: station
        )
        let result = try decode(TrackMetadataResult.self, from: data)
        guard result.status == "success", result.ref == ref else {
            throw SoundsibleError.decoding("The station did not confirm the file change.")
        }
    }

    @discardableResult
    public func deleteFromLibrary(
        ref: Ref,
        idempotencyKey: UUID = UUID(),
        using station: ServerConnection
    ) async throws -> CommandResult {
        try await sendCommand(.deleteFromLibrary, CommandRequest(ref: ref), idempotencyKey: idempotencyKey, using: station)
    }

    @discardableResult
    public func removeDownload(
        ref: Ref,
        idempotencyKey: UUID = UUID(),
        using station: ServerConnection
    ) async throws -> CommandResult {
        try await sendCommand(.removeDownload, CommandRequest(ref: ref), idempotencyKey: idempotencyKey, using: station)
    }

    public func clearFailedDownloads(using station: ServerConnection) async throws -> Int {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        struct ClearedResponse: Decodable {
            let removed: Int?
        }
        let (data, _) = try await perform("DELETE", "/api/downloader/queue/failed", body: nil, using: station)
        return try decode(ClearedResponse.self, from: data).removed ?? 0
    }

    public func clearAllDownloads(using station: ServerConnection) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        _ = try await perform("DELETE", "/api/downloader/queue", body: nil, using: station)
    }

    public func loudnessStatus(using station: ServerConnection) async throws -> LoudnessStatusResponse {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        return try await get("/api/loudness/status", using: station)
    }

    @discardableResult
    public func requestLoudness(trackIDs: [String], using station: ServerConnection) async throws -> Int {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        struct RequestBody: Encodable { let track_ids: [String] }
        struct QueuedResponse: Decodable { let queued: Int? }
        let body = try encoder.encode(RequestBody(track_ids: Array(trackIDs.prefix(25))))
        let (data, _) = try await perform("POST", "/api/loudness/request", body: body, using: station)
        return try decode(QueuedResponse.self, from: data).queued ?? 0
    }

    public func libraryScanStatus(using station: ServerConnection) async throws -> LibraryScanStatus {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        return try await get("/api/library/scan", using: station)
    }

    public func triggerLibraryScan(path: String? = nil, using station: ServerConnection) async throws -> LibraryScanStatus {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        struct ScanBody: Encodable { let path: String? }
        let body = try encoder.encode(ScanBody(path: path))
        let (data, _) = try await perform("POST", "/api/library/scan", body: body, using: station)
        return try decode(LibraryScanStatus.self, from: data)
    }

    public func purgeMissingLibraryFiles(using station: ServerConnection) async throws -> LibraryMaintenanceResult {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform("POST", "/api/library/purge-missing", body: Data("{}".utf8), using: station)
        return try decode(LibraryMaintenanceResult.self, from: data)
    }

    public func repairLibrary(
        dryRun: Bool = true,
        limit: Int? = nil,
        using station: ServerConnection
    ) async throws -> LibraryMaintenanceResult {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        struct RepairBody: Encodable {
            let dry_run: Bool
            let limit: Int?
        }
        let body = try encoder.encode(RepairBody(dry_run: dryRun, limit: limit))
        let (data, _) = try await perform("POST", "/api/library/repair", body: body, using: station)
        return try decode(LibraryMaintenanceResult.self, from: data)
    }

    public func subsonicStatus(using station: ServerConnection) async throws -> SubsonicAccessStatus {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        return try await get("/api/auth/subsonic", using: station)
    }

    public func rotateSubsonicPassword(using station: ServerConnection) async throws -> SubsonicAccessStatus {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform("POST", "/api/auth/subsonic", body: Data("{}".utf8), using: station)
        return try decode(SubsonicAccessStatus.self, from: data)
    }

    public func revokeSubsonicPassword(using station: ServerConnection) async throws -> SubsonicAccessStatus {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform("DELETE", "/api/auth/subsonic", body: nil, using: station)
        return try decode(SubsonicAccessStatus.self, from: data)
    }
}
