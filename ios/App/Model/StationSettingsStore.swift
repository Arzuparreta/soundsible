import Foundation
import SoundsibleContract
import SoundsibleCore

@MainActor
@Observable
final class StationSettingsStore {
    private(set) var playbackSettings: PlaybackSettingsResponse?
    private(set) var loudnessStatus: LoudnessStatusResponse?
    private(set) var discoveryLearning: Bool?
    private(set) var podcastCountrySettings: PodcastCountrySettingsResponse?
    private(set) var downloaderPreferences: DownloaderPreferences?
    private(set) var downloadQueue: DownloadQueueResponse?
    private(set) var downloadLogLines: [String] = []
    private(set) var libraryScanStatus: LibraryScanStatus?
    private(set) var updatesStatus: StationUpdatesStatus?
    private(set) var componentsStatus: StationComponentsStatus?
    private(set) var scrobbleStatus: ScrobbleStatusResponse?
    private(set) var subsonicStatus: SubsonicAccessStatus?
    private(set) var pairedDevices: [PairedDeviceSummary] = []
    private(set) var pairingSessions: [StationPairingSession] = []
    private(set) var usersResponse: StationUsersResponse?
    private(set) var invites: [StationInviteSummary] = []
    private(set) var migrationJobs: [MigrationJob] = []
    private(set) var activeMigrationJob: MigrationJob?

    private(set) var isSavingPlayback = false
    private(set) var isLoading = false

    func reset() {
        playbackSettings = nil
        loudnessStatus = nil
        discoveryLearning = nil
        podcastCountrySettings = nil
        downloaderPreferences = nil
        downloadQueue = nil
        downloadLogLines = []
        libraryScanStatus = nil
        updatesStatus = nil
        componentsStatus = nil
        scrobbleStatus = nil
        subsonicStatus = nil
        pairedDevices = []
        pairingSessions = []
        usersResponse = nil
        invites = []
        migrationJobs = []
        activeMigrationJob = nil
        isSavingPlayback = false
        isLoading = false
    }

    // MARK: - Live Socket Patches

    func applyDownloaderUpdate(_ update: DownloaderUpdate) {
        guard var queue = downloadQueue else { return }
        let targetRef: Ref = update.id.contains(":") ? update.id : "download:\(update.id)"
        guard let idx = queue.jobs.firstIndex(where: { $0.ref == targetRef || $0.ref == update.id }) else {
            return
        }
        switch update.status {
        case .downloading: queue.jobs[idx].status = .downloading
        case .pending: queue.jobs[idx].status = .pending
        case .failed: queue.jobs[idx].status = .failed
        case .interrupted: queue.jobs[idx].status = .interrupted
        case .completed, .unknown:
            if update.status == .completed {
                queue.jobs.remove(at: idx)
                downloadQueue = queue
                return
            }
        }
        if let pct = update.progressPercent { queue.jobs[idx].progressPercent = pct }
        if let phase = update.phase {
            switch phase {
            case .downloading: queue.jobs[idx].phase = nil
            case .processing: queue.jobs[idx].phase = .processing
            case let .unknown(v): queue.jobs[idx].phase = .unknown(v)
            }
        }
        let meta = [update.speed, update.eta].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " • ")
        if !meta.isEmpty { queue.jobs[idx].detail = meta }
        downloadQueue = queue
    }

    func appendDownloaderLog(_ entry: DownloaderLog) {
        let lines = entry.data.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard !lines.isEmpty else { return }
        downloadLogLines.append(contentsOf: lines)
        if downloadLogLines.count > 200 {
            downloadLogLines.removeFirst(downloadLogLines.count - 200)
        }
    }

    // MARK: - Refreshers & Mutations

    func refreshPlaybackSettings(using client: SoundsibleClient, station: ServerConnection) async {
        do {
            playbackSettings = try await client.playbackSettings(using: station)
        } catch {
            Log.network.debug("Playback settings load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setAutoplayDefault(_ enabled: Bool, using client: SoundsibleClient, station: ServerConnection) async throws {
        isSavingPlayback = true
        defer { isSavingPlayback = false }
        try await client.setAutoplayDefault(enabled, using: station)
        playbackSettings = try await client.playbackSettings(using: station)
    }

    func setVolumeLeveling(_ enabled: Bool, using client: SoundsibleClient, station: ServerConnection) async throws {
        isSavingPlayback = true
        defer { isSavingPlayback = false }
        try await client.setVolumeLeveling(enabled, using: station)
        playbackSettings = try await client.playbackSettings(using: station)
    }

    func setDjMixing(_ enabled: Bool, using client: SoundsibleClient, station: ServerConnection) async throws {
        isSavingPlayback = true
        defer { isSavingPlayback = false }
        try await client.setDjMixing(enabled, using: station)
        playbackSettings = try await client.playbackSettings(using: station)
    }

    func refreshLoudnessStatus(using client: SoundsibleClient, station: ServerConnection) async {
        do {
            loudnessStatus = try await client.loudnessStatus(using: station)
        } catch {
            Log.network.debug("Loudness status load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func refreshDownloadQueue(using client: SoundsibleClient, station: ServerConnection) async throws {
        downloadQueue = try await client.stationDownloadQueue(using: station)
    }

    func refreshDownloaderPreferences(using client: SoundsibleClient, station: ServerConnection) async throws {
        downloaderPreferences = try await client.downloaderPreferences(using: station)
    }

    func updateDownloaderPreferences(
        _ update: DownloaderPreferencesUpdate,
        using client: SoundsibleClient,
        station: ServerConnection
    ) async throws {
        downloaderPreferences = try await client.updateDownloaderPreferences(update, using: station)
    }

    func refreshLibraryMaintenance(using client: SoundsibleClient, station: ServerConnection) async {
        async let scan = try? client.libraryScanStatus(using: station)
        async let loudness = try? client.loudnessStatus(using: station)
        libraryScanStatus = await scan
        if let loudness = await loudness { loudnessStatus = loudness }
    }

    func triggerLibraryScan(using client: SoundsibleClient, station: ServerConnection) async throws {
        libraryScanStatus = try await client.triggerLibraryScan(using: station)
    }

    func refreshUpdates(using client: SoundsibleClient, station: ServerConnection) async throws {
        updatesStatus = try await client.stationUpdates(using: station)
    }

    func checkUpdates(using client: SoundsibleClient, station: ServerConnection) async throws {
        updatesStatus = try await client.checkStationUpdates(using: station)
    }

    func refreshComponents(using client: SoundsibleClient, station: ServerConnection) async throws {
        componentsStatus = try await client.stationComponents(using: station)
    }

    func refreshScrobble(using client: SoundsibleClient, station: ServerConnection) async throws {
        scrobbleStatus = try await client.scrobbleStatus(using: station)
    }

    func refreshSubsonic(using client: SoundsibleClient, station: ServerConnection) async throws {
        subsonicStatus = try await client.subsonicStatus(using: station)
    }

    func rotateSubsonic(using client: SoundsibleClient, station: ServerConnection) async throws {
        subsonicStatus = try await client.rotateSubsonicPassword(using: station)
    }

    func revokeSubsonic(using client: SoundsibleClient, station: ServerConnection) async throws {
        subsonicStatus = try await client.revokeSubsonicPassword(using: station)
    }

    func refreshPairedDevices(using client: SoundsibleClient, station: ServerConnection) async throws {
        pairedDevices = try await client.pairedDevices(using: station)
    }

    func refreshPairingSessions(using client: SoundsibleClient, station: ServerConnection) async throws {
        pairingSessions = try await client.pairingSessions(using: station)
    }

    func refreshUsersAndInvites(using client: SoundsibleClient, station: ServerConnection) async throws {
        usersResponse = try await client.stationUsers(using: station)
        invites = try await client.stationInvites(using: station)
    }

    func refreshMigrationJobs(using client: SoundsibleClient, station: ServerConnection) async throws {
        migrationJobs = try await client.migrationJobs(using: station)
    }

    func loadMigrationJob(id: String, using client: SoundsibleClient, station: ServerConnection) async throws {
        activeMigrationJob = try await client.migrationJob(id: id, using: station)
    }
}
