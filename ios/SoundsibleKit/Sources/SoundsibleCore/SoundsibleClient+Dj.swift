import Foundation
import SoundsibleContract

public struct DjSourceTrackInput: Encodable, Sendable {
    public var id: String
    public var trackId: String?
    public var youtubeId: String?
    public var itemId: String?
    public var title: String
    public var artist: String
    public var album: String?
    public var duration: Double?
    public var cover: String?
    public var source: String?

    enum CodingKeys: String, CodingKey {
        case id
        case trackId = "track_id"
        case youtubeId = "youtube_id"
        case itemId = "item_id"
        case title, artist, album, duration, cover, source
    }

    public init(
        id: String,
        trackId: String? = nil,
        youtubeId: String? = nil,
        itemId: String? = nil,
        title: String,
        artist: String,
        album: String? = nil,
        duration: Double? = nil,
        cover: String? = nil,
        source: String? = nil
    ) {
        self.id = id
        self.trackId = trackId
        self.youtubeId = youtubeId
        self.itemId = itemId
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.cover = cover
        self.source = source
    }
}

public struct DjSourceInput: Encodable, Sendable {
    public var id: String
    public var label: String
    public var activation: Int
    public var tracks: [DjSourceTrackInput]

    public init(id: String, label: String, activation: Int, tracks: [DjSourceTrackInput]) {
        self.id = id
        self.label = label
        self.activation = activation
        self.tracks = tracks
    }
}

public struct DjRouteOccurrenceInput: Encodable, Sendable {
    public var id: String
    public var trackId: String?
    public var youtubeId: String?
    public var itemId: String?
    public var title: String
    public var artist: String
    public var album: String?
    public var duration: Double?
    public var source: String?
    public var queueId: String
    public var routeKind: String?

    enum CodingKeys: String, CodingKey {
        case id
        case trackId = "track_id"
        case youtubeId = "youtube_id"
        case itemId = "item_id"
        case title, artist, album, duration, source
        case queueId = "queue_id"
        case routeKind = "route_kind"
    }

    public init(
        id: String,
        trackId: String? = nil,
        youtubeId: String? = nil,
        itemId: String? = nil,
        title: String,
        artist: String,
        album: String? = nil,
        duration: Double? = nil,
        source: String? = nil,
        queueId: String,
        routeKind: String? = nil
    ) {
        self.id = id
        self.trackId = trackId
        self.youtubeId = youtubeId
        self.itemId = itemId
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.source = source
        self.queueId = queueId
        self.routeKind = routeKind
    }
}

public struct DjPlacementRequestEntry: Encodable, Sendable {
    public var track: DjSourceTrackInput
    public var requestedQueueId: String
    public var beforeQueueId: String?

    enum CodingKeys: String, CodingKey {
        case track
        case requestedQueueId = "requested_queue_id"
        case beforeQueueId = "before_queue_id"
    }

    public init(track: DjSourceTrackInput, requestedQueueId: String, beforeQueueId: String? = nil) {
        self.track = track
        self.requestedQueueId = requestedQueueId
        self.beforeQueueId = beforeQueueId
    }
}

extension SoundsibleClient {

    public func djPlan(
        sources: [DjSourceInput],
        seed: DjSourceTrackInput? = nil,
        heard: [DjSourceTrackInput] = [],
        exploration: [DjSourceTrackInput]? = nil,
        sourcePolicy: String = "explicit",
        exclude: [String] = [],
        limit: Int = 8,
        segmentIndex: Int = 0,
        recovery: Bool = false,
        scope: DjWorkScope? = nil,
        using station: ServerConnection
    ) async throws -> DjRouteResponse {
        struct PlanBody: Encodable {
            let sources: [DjSourceInput]
            let seed: DjSourceTrackInput?
            let heard: [DjSourceTrackInput]
            let exploration: [DjSourceTrackInput]?
            let source_policy: String
            let exclude: [String]
            let limit: Int
            let segment_index: Int
            let recovery: Bool?
        }
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let body = try encoder.encode(
            PlanBody(
                sources: sources,
                seed: seed,
                heard: heard,
                exploration: exploration,
                source_policy: sourcePolicy,
                exclude: exclude,
                limit: limit,
                segment_index: segmentIndex,
                recovery: recovery ? true : nil
            )
        )
        let (data, _) = try await perform(
            "POST",
            "/api/discovery/music/dj-plan",
            body: body,
            extraHeaders: scope?.headers ?? [:],
            using: station
        )
        return try decode(DjRouteResponse.self, from: data)
    }

    public func djPlace(
        seed: DjSourceTrackInput,
        route: [DjRouteOccurrenceInput],
        track: DjSourceTrackInput,
        requestedQueueId: String,
        beforeQueueId: String? = nil,
        exclude: [String] = [],
        scope: DjWorkScope? = nil,
        using station: ServerConnection
    ) async throws -> DjPlacementResponse {
        struct PlaceBody: Encodable {
            let seed: DjSourceTrackInput
            let route: [DjRouteOccurrenceInput]
            let track: DjSourceTrackInput
            let requested_queue_id: String
            let before_queue_id: String?
            let exclude: [String]
        }
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let body = try encoder.encode(
            PlaceBody(
                seed: seed,
                route: route,
                track: track,
                requested_queue_id: requestedQueueId,
                before_queue_id: beforeQueueId,
                exclude: exclude
            )
        )
        let (data, _) = try await perform(
            "POST",
            "/api/discovery/music/dj-place",
            body: body,
            extraHeaders: scope?.headers ?? [:],
            using: station
        )
        return try decode(DjPlacementResponse.self, from: data)
    }

    public func djPlaceGroup(
        seed: DjSourceTrackInput,
        route: [DjRouteOccurrenceInput],
        requests: [DjPlacementRequestEntry],
        exclude: [String] = [],
        scope: DjWorkScope? = nil,
        using station: ServerConnection
    ) async throws -> [DjPlacementResponse] {
        struct PlaceGroupBody: Encodable {
            let seed: DjSourceTrackInput
            let route: [DjRouteOccurrenceInput]
            let requests: [DjPlacementRequestEntry]
            let exclude: [String]
        }
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let body = try encoder.encode(
            PlaceGroupBody(seed: seed, route: route, requests: requests, exclude: exclude)
        )
        let (data, _) = try await perform(
            "POST",
            "/api/discovery/music/dj-place",
            body: body,
            extraHeaders: scope?.headers ?? [:],
            using: station
        )
        return try decode(DjPlacementsResponse.self, from: data).placements
    }

    public func djRepair(
        seed: DjSourceTrackInput,
        route: [DjRouteOccurrenceInput],
        exclude: [String] = [],
        limit: Int? = nil,
        scope: DjWorkScope? = nil,
        using station: ServerConnection
    ) async throws -> DjRepairResponse {
        struct RepairBody: Encodable {
            let seed: DjSourceTrackInput
            let route: [DjRouteOccurrenceInput]
            let exclude: [String]
            let limit: Int?
        }
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let body = try encoder.encode(RepairBody(seed: seed, route: route, exclude: exclude, limit: limit))
        let (data, _) = try await perform(
            "POST",
            "/api/discovery/music/dj-repair",
            body: body,
            extraHeaders: scope?.headers ?? [:],
            using: station
        )
        return try decode(DjRepairResponse.self, from: data)
    }

    public func djTransition(
        from outgoing: DjSourceTrackInput,
        to incoming: DjSourceTrackInput,
        scope: DjWorkScope? = nil,
        using station: ServerConnection
    ) async throws -> DjTransitionResponse {
        struct TransitionBody: Encodable {
            let from: DjSourceTrackInput
            let to: DjSourceTrackInput
        }
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let body = try encoder.encode(TransitionBody(from: outgoing, to: incoming))
        let (data, _) = try await perform(
            "POST",
            "/api/discovery/music/dj-transition",
            body: body,
            extraHeaders: scope?.headers ?? [:],
            using: station
        )
        return try decode(DjTransitionResponse.self, from: data)
    }

    public func djSyncWork(
        tracks: [DjSourceTrackInput],
        revision: Int,
        scope: DjWorkScope? = nil,
        using station: ServerConnection
    ) async throws {
        struct WorkBody: Encodable {
            let tracks: [DjSourceTrackInput]
            let revision: Int
        }
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let body = try encoder.encode(WorkBody(tracks: tracks, revision: revision))
        _ = try await perform("POST", "/api/discovery/music/dj-work", body: body, extraHeaders: scope?.headers ?? [:], using: station)
    }

    public func djCloseWork(scope: DjWorkScope? = nil, using station: ServerConnection) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        _ = try await perform("POST", "/api/discovery/music/dj-work", body: Data("{\"active\":false}".utf8), extraHeaders: scope?.headers ?? [:], using: station)
    }

    public func djCancelWork(requestID: String, scope: DjWorkScope? = nil, using station: ServerConnection) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let body = try encoder.encode(["cancel_request": requestID])
        _ = try await perform("POST", "/api/discovery/music/dj-work", body: body, extraHeaders: scope?.headers ?? [:], using: station)
    }
}
