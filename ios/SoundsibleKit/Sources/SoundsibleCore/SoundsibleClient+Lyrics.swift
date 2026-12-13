import Foundation
import SoundsibleContract

extension SoundsibleClient {
    /// Fetch synced or plain lyrics for a playable reference, waiting for any pending offset write.
    public func lyrics(
        ref: String,
        refresh: Bool = false,
        using station: ServerConnection? = nil
    ) async throws -> LyricsDocument {
        guard let encoded = ref.addingPercentEncoding(withAllowedCharacters: .soundsibleRefSegment) else {
            throw SoundsibleError.transport("Could not encode the content reference.")
        }
        // A reopened reader should see any save still finishing from the previous view.
        if let lyricsWrite { _ = await lyricsWrite.task.result }
        try Task.checkCancellation()
        if let station, station != connection { throw CancellationError() }
        let suffix = refresh ? "?refresh=1" : ""
        let (data, _) = try await perform("GET", "/api/v1/lyrics/\(encoded)\(suffix)", body: nil, using: station)
        try Task.checkCancellation()
        if let station, station != connection { throw CancellationError() }
        return LyricsDocument(try decode(LyricsReadResponse.self, from: data))
    }

    /// Persist a per-track lyric timing offset in milliseconds, serialized per client.
    public func setLyricsOffset(_ offsetMs: Int?, ref: Ref, using station: ServerConnection) async throws -> Int? {
        guard let encoded = ref.addingPercentEncoding(withAllowedCharacters: .soundsibleRefSegment) else {
            throw SoundsibleError.transport("Could not encode the content reference.")
        }
        let previous = lyricsWrite?.task
        let id = UUID()
        let task = Task {
            if let previous { _ = await previous.result }
            guard station == connection else { throw CancellationError() }
            let body = try encoder.encode(["offset_ms": offsetMs])
            let (data, _) = try await perform("PUT", "/api/v1/lyrics/\(encoded)/offset", body: body, using: station)
            return try decode(LyricsOffset.self, from: data).offsetMs
        }
        lyricsWrite = (id, task)
        defer { if lyricsWrite?.id == id { lyricsWrite = nil } }
        return try await task.value
    }
}
