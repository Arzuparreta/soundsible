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
    var library: OfflineLibrary {
        didSet { newestFirstCache = nil }
    }
    @ObservationIgnored private var newestFirstCache: [OfflineTrack]?

    /// The stored copies, most recently downloaded first. Sorted once per
    /// change to the library rather than on every redraw of a list that
    /// also shows transfer progress.
    var tracksNewestFirst: [OfflineTrack] {
        // Read the library first so observers track it on a cache hit too.
        let library = self.library
        if let newestFirstCache { return newestFirstCache }
        let sorted = library.tracks.values.sorted { $0.downloadedAt > $1.downloadedAt }
        newestFirstCache = sorted
        return sorted
    }
    static let shared = OfflineStore()
    static let sessionIdentifier = "com.soundsible.player.offline"

    var transfers: [String: OfflineTransfer] = [:]
    var progress: [String: Double] = [:]
    var preparingPinIDs: Set<String> = []
    let base: URL
    private(set) var owner: String?
    var scope: UUID = UUID()
    var directory: URL?
    var indexURL: URL?
    var pendingURL: URL?
    var removalFailed = false
    var backgroundCompletion: (() -> Void)?
    @ObservationIgnored lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: OfflineSessionDelegate(store: self), delegateQueue: .main)
    }()

    var restored = false
    var mediaAccess: MediaAccess?

    private init() {
        base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        library = OfflineLibrary(byteBudget: Self.storedBudget(for: nil))
        useConnection(KeychainTokenStore.shared.load(), allowLegacy: true)
    }

    func updateMediaAccess(_ access: MediaAccess?) {
        mediaAccess = access
    }

    var legacyMarker: URL { base.appendingPathComponent("offline-legacy-owner") }

    func retireUnclaimedLegacyCopies() {
        guard owner == nil, !FileManager.default.fileExists(atPath: legacyMarker.path) else { return }
        _ = recordLegacyOwner("retired")
    }

    func recordLegacyOwner(_ owner: String) -> Bool {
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
        preparingPinIDs = []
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

    func read<Value: Decodable>(_ type: Value.Type, from url: URL?) -> Value? {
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

    // MARK: - Housekeeping

    func applyBudget() {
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
    func persist() -> Bool {
        guard let indexURL else { return false }
        do {
            try JSONEncoder().encode(Array(library.tracks.values)).write(to: indexURL, options: .atomic)
            return true
        } catch {
            Log.offline.error("Could not persist offline index (error \((error as NSError).code))")
            return false
        }
    }

    func excludeFromBackup() {
        guard var url = directory else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    static let legacyBudgetKey = PreferenceKeys.legacyOfflineBudget

    static func budgetKey(for owner: String) -> String {
        PreferenceKeys.offlineBudget(owner: owner)
    }

    static func storedBudget(for owner: String?) -> Int64? {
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

    static func isAudioResponse(_ response: HTTPURLResponse) -> Bool {
        let mime = normalizedMime(for: response)
        if mime.hasPrefix("text/")
            || mime == "application/json"
            || mime == "application/problem+json"
            || mime == "application/xml"
            || mime == "application/xhtml+xml" {
            return false
        }
        return true
    }

    static func fileExtension(for response: HTTPURLResponse, fallback: String) -> String {
        switch normalizedMime(for: response) {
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

    private static func normalizedMime(for response: HTTPURLResponse) -> String {
        (response.value(forHTTPHeaderField: "Content-Type") ?? "")
            .split(separator: ";")
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
    }
}
