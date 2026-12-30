import Foundation
import SoundsibleContract

/// What the engine needs to know about who asks for DJ work.
///
/// `X-Soundsible-Work` is JSON (`shared/work_scope.py` reads `client` and
/// `epoch` from it), `X-Soundsible-Work-Request` names one plan/place/repair so
/// it can be cancelled, and `X-Soundsible-Dj-Rates` is `fixed` on Apple mobile,
/// as in `ui_web/src/lib/http.ts`.
public struct DjWorkScope: Equatable, Sendable {
    public var client: String
    public var epoch: Int
    public var requestID: String?
    public var rates: String

    public init(client: String, epoch: Int, requestID: String? = nil, rates: String = "fixed") {
        self.client = client
        self.epoch = epoch
        self.requestID = requestID
        self.rates = rates
    }

    /// Compact JSON with the keys in the order the web sends them.
    public var ownerJSON: String {
        let escaped = client.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "{\"client\":\"\(escaped)\",\"epoch\":\(epoch)}"
    }

    public var headers: [String: String] {
        var headers = [
            "X-Soundsible-Work": ownerJSON,
            "X-Soundsible-Dj-Rates": rates,
        ]
        if let requestID { headers["X-Soundsible-Work-Request"] = requestID }
        return headers
    }
}

/// Owns the work identity of the DJ in this process and what follows from it:
/// one owner per session, one request id per plan/place/repair, the older
/// request of a kind cancelled when a newer one starts, and bounded retries
/// while the engine is still warming up.
///
/// The client name is new in every process, as on the web and Android. The
/// engine keeps the highest epoch it has seen for a name and refuses lower
/// ones as obsolete, while the epoch here starts again at zero: a name kept
/// across launches made every DJ start after a relaunch fail with 409.
public final class DjWorkClient: @unchecked Sendable {
    public static let maxWarmingRetries = 3

    private enum Kind: Hashable { case plan, place, repair }

    private struct Flight {
        let id: String
        let cancel: @Sendable () -> Void
    }

    private let lock = NSLock()
    private weak var client: SoundsibleClient?
    private let clientID: String
    private let rates: String
    private let sleep: @Sendable (Double) async throws -> Void
    private var epoch = 0
    private var flights: [Kind: Flight] = [:]

    init(
        clientID: String? = nil,
        rates: String = "fixed",
        sleep: @escaping @Sendable (Double) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.clientID = clientID ?? "ios-\(UUID().uuidString.lowercased())"
        self.rates = rates
        self.sleep = sleep
    }

    func attach(_ client: SoundsibleClient) {
        lock.withLock { self.client = client }
    }

    /// A new DJ session is a new epoch: the engine retires the previous one's work.
    @discardableResult
    public func beginSession() -> Int {
        let (value, old): (Int, [Flight]) = lock.withLock {
            epoch += 1
            let old = Array(flights.values)
            flights.removeAll()
            return (epoch, old)
        }
        old.forEach { $0.cancel() }
        return value
    }

    public var scope: DjWorkScope {
        lock.withLock { DjWorkScope(client: clientID, epoch: epoch, rates: rates) }
    }

    private func requireClient() throws -> SoundsibleClient {
        guard let client = lock.withLock({ self.client }) else { throw SoundsibleError.notConfigured }
        return client
    }

    public func endSession(using station: ServerConnection) async {
        let (old, scope): ([Flight], DjWorkScope) = lock.withLock {
            let old = Array(flights.values)
            flights.removeAll()
            return (old, DjWorkScope(client: clientID, epoch: epoch, rates: rates))
        }
        old.forEach { $0.cancel() }
        try? await requireClient().djCloseWork(scope: scope, using: station)
    }

    public func syncWork(tracks: [DjSourceTrackInput], revision: Int, using station: ServerConnection) async throws {
        try await requireClient().djSyncWork(tracks: tracks, revision: revision, scope: scope, using: station)
    }

    // MARK: - Requests

    public func plan(
        sources: [DjSourceInput],
        seed: DjSourceTrackInput? = nil,
        heard: [DjSourceTrackInput] = [],
        exploration: [DjSourceTrackInput]? = nil,
        sourcePolicy: String = "explicit",
        exclude: [String] = [],
        limit: Int = 8,
        segmentIndex: Int = 0,
        recovery: Bool = false,
        using station: ServerConnection
    ) async throws -> DjRouteResponse {
        var attempt = 0
        while true {
            let response = try await run(.plan, station: station) { client, scope in
                try await client.djPlan(
                    sources: sources, seed: seed, heard: heard, exploration: exploration,
                    sourcePolicy: sourcePolicy, exclude: exclude, limit: limit,
                    segmentIndex: segmentIndex, recovery: recovery, scope: scope, using: station
                )
            }
            let temporaryEmpty = response.warming == true || response.emptyReason == .temporaryFailure
            guard temporaryEmpty, response.items.isEmpty, response.opening == nil,
                  attempt < Self.maxWarmingRetries else { return response }
            attempt += 1
            try await sleep(min(max(response.retryAfter ?? 1, 0.25), 10))
        }
    }

    public func place(
        seed: DjSourceTrackInput,
        route: [DjRouteOccurrenceInput],
        track: DjSourceTrackInput,
        requestedQueueId: String,
        beforeQueueId: String? = nil,
        exclude: [String] = [],
        using station: ServerConnection
    ) async throws -> DjPlacementResponse {
        try await run(.place, station: station) { client, scope in
            try await client.djPlace(
                seed: seed, route: route, track: track, requestedQueueId: requestedQueueId,
                beforeQueueId: beforeQueueId, exclude: exclude, scope: scope, using: station
            )
        }
    }

    public func placeGroup(
        seed: DjSourceTrackInput,
        route: [DjRouteOccurrenceInput],
        requests: [DjPlacementRequestEntry],
        exclude: [String] = [],
        using station: ServerConnection
    ) async throws -> [DjPlacementResponse] {
        try await run(.place, station: station) { client, scope in
            try await client.djPlaceGroup(
                seed: seed, route: route, requests: requests, exclude: exclude, scope: scope, using: station
            )
        }
    }

    public func repair(
        seed: DjSourceTrackInput,
        route: [DjRouteOccurrenceInput],
        exclude: [String] = [],
        limit: Int? = nil,
        using station: ServerConnection
    ) async throws -> DjRepairResponse {
        try await run(.repair, station: station) { client, scope in
            try await client.djRepair(
                seed: seed, route: route, exclude: exclude, limit: limit, scope: scope, using: station
            )
        }
    }

    public func transition(
        from outgoing: DjSourceTrackInput,
        to incoming: DjSourceTrackInput,
        using station: ServerConnection
    ) async throws -> DjTransitionResponse {
        let client = try requireClient()
        return try await client.djTransition(from: outgoing, to: incoming, scope: scope, using: station)
    }

    /// Runs one request under its own id. A newer request of the same kind
    /// supersedes it: the task is cancelled and the engine told to drop it.
    private func run<T: Sendable>(
        _ kind: Kind,
        station: ServerConnection,
        _ body: @escaping @Sendable (SoundsibleClient, DjWorkScope) async throws -> T
    ) async throws -> T {
        let client = try requireClient()
        let id = "req-\(UUID().uuidString.lowercased())"
        var scope = self.scope
        scope.requestID = id
        let owner = scope
        let task = Task { try await body(client, owner) }
        let cancelOnEngine: @Sendable () -> Void = {
            Task { try? await client.djCancelWork(requestID: id, scope: owner, using: station) }
        }
        let cancelAll: @Sendable () -> Void = {
            task.cancel()
            cancelOnEngine()
        }
        let flight = Flight(id: id, cancel: cancelAll)
        let previous: Flight? = lock.withLock {
            let previous = flights[kind]
            flights[kind] = flight
            return previous
        }
        previous?.cancel()
        defer {
            lock.withLock {
                if flights[kind]?.id == id { flights[kind] = nil }
            }
        }
        do {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                cancelAll()
            }
        }
    }
}
