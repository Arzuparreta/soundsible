import Foundation
import SoundsibleContract

public enum MigrationTrackDecision: Sendable, Equatable {
    case useLibraryTrack(String)
    case useCandidate(MigrationCandidate)
    case skip
}

extension SoundsibleClient {
    public func migrationJobs(using station: ServerConnection) async throws -> [MigrationJob] {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform("GET", "/api/migration/jobs", body: nil, using: station)
        return try decode(MigrationJobsResponse.self, from: data).jobs
    }

    public func migrationJob(id: String, using station: ServerConnection) async throws -> MigrationJob {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard let segment = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw SoundsibleError.transport("Could not encode migration job ID.")
        }
        let (data, _) = try await perform("GET", "/api/migration/jobs/\(segment)", body: nil, using: station)
        return try decode(MigrationJobResponse.self, from: data).job
    }

    public func uploadMigration(
        filename: String,
        mimeType: String = "application/octet-stream",
        fileData: Data,
        using station: ServerConnection
    ) async throws -> MigrationJobResponse {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        var form = MultipartFormData()
        form.addFile(name: "file", filename: filename, mimeType: mimeType, data: fileData)
        let (data, _) = try await perform(
            "POST",
            "/api/migration/jobs",
            body: form.finalize(),
            contentType: form.contentType,
            using: station
        )
        return try decode(MigrationJobResponse.self, from: data)
    }

    public func startMigration(
        jobID: String,
        includeLibrary: Bool,
        playlistIDs: [String]?,
        playlistNames: [String: String] = [:],
        using station: ServerConnection
    ) async throws -> MigrationJob {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard let segment = jobID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw SoundsibleError.transport("Could not encode migration job ID.")
        }
        struct StartBody: Encodable {
            let include_library: Bool
            let playlist_ids: [String]?
            let playlist_names: [String: String]
        }
        let body = try encoder.encode(
            StartBody(include_library: includeLibrary, playlist_ids: playlistIDs, playlist_names: playlistNames)
        )
        let (data, _) = try await perform("POST", "/api/migration/jobs/\(segment)/start", body: body, using: station)
        return try decode(MigrationJobResponse.self, from: data).job
    }

    public func controlMigration(
        jobID: String,
        action: String,
        using station: ServerConnection
    ) async throws -> MigrationJob {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard let segment = jobID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw SoundsibleError.transport("Could not encode migration job ID.")
        }
        let body = try encoder.encode(["action": action])
        let (data, _) = try await perform("POST", "/api/migration/jobs/\(segment)/control", body: body, using: station)
        return try decode(MigrationJobResponse.self, from: data).job
    }

    public func decideMigrationTrack(
        jobID: String,
        sourceKey: String,
        decision: MigrationTrackDecision,
        using station: ServerConnection
    ) async throws -> MigrationJob {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard let segment = jobID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw SoundsibleError.transport("Could not encode migration job ID.")
        }
        struct DecisionBody: Encodable {
            let source_key: String
            let decision: String
            let track_id: String?
            let candidate: MigrationCandidate?
        }
        let payload: DecisionBody
        switch decision {
        case let .useLibraryTrack(trackID):
            payload = DecisionBody(source_key: sourceKey, decision: "use_library_track", track_id: trackID, candidate: nil)
        case let .useCandidate(candidate):
            payload = DecisionBody(source_key: sourceKey, decision: "use_candidate", track_id: nil, candidate: candidate)
        case .skip:
            payload = DecisionBody(source_key: sourceKey, decision: "skip", track_id: nil, candidate: nil)
        }
        let body = try encoder.encode(payload)
        let (data, _) = try await perform("POST", "/api/migration/jobs/\(segment)/decision", body: body, using: station)
        return try decode(MigrationJobResponse.self, from: data).job
    }
}
