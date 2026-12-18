import Foundation
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign

/// Every UserDefaults key the app writes, in one place.
nonisolated enum PreferenceKeys {
    static let themeMode = "com.soundsible.pref.themeMode"
    static let customCanvas = "com.soundsible.pref.customCanvas"
    static let customAccent = "com.soundsible.pref.customAccent"
    static let customScheme = "com.soundsible.pref.customScheme"
    static let compactDensity = "com.soundsible.pref.compactDensity"
    static let highContrast = "com.soundsible.pref.highContrast"
    static let reduceMotion = "com.soundsible.pref.reduceMotion"
    static let accentSource = "com.soundsible.pref.accentSource"
    static let hapticsEnabled = "com.soundsible.pref.haptics"
    static let musicSpeed = "com.soundsible.pref.musicSpeed"
    static let podcastSpeed = "com.soundsible.pref.podcastSpeed"
    static let podcastSkipBack = "com.soundsible.pref.podcastSkipBack"
    static let podcastSkipForward = "com.soundsible.pref.podcastSkipForward"
    static let crossfadeSeconds = "com.soundsible.player.crossfade"
    static let primaryTabs = "com.soundsible.pref.primaryTabs"
    static let largerTapTargets = "com.soundsible.pref.largerTapTargets"

    // Library browsing, kept from the keys `@AppStorage` used before.
    static let librarySegment = "library:segment"
    static let librarySongsSort = "library:sort"
    static let librarySongsFilter = "library:filter"
    static let libraryAlbumSort = "library:albumSort"
    static let libraryAlbumFilter = "library:albumFilter"

    /// Retired browse cache; `retired` marks it as claimed by the synced collection.
    static let browseCacheOwner = "browse-cache-owner"

    static let deviceID = "com.soundsible.player.device-id"
    static let deviceName = "com.soundsible.player.device-name"

    /// The offline storage budget from before budgets belonged to an owner.
    static let legacyOfflineBudget = "com.soundsible.player.offline-budget"

    static func offlineBudget(owner: String) -> String {
        "\(legacyOfflineBudget).\(owner)"
    }

    /// The podcast-progress account verified for one pairing.
    static func podcastOwner(fingerprint: String) -> String {
        "com.soundsible.player.podcast-owner." + fingerprint
    }

    static func searchHistory(owner: String) -> String {
        "music-search-history.\(owner)"
    }

    static func searchSupported(owner: String) -> String {
        "music-search-supported.\(owner)"
    }
}

@MainActor
@Observable
final class PreferencesStore {
    private typealias Keys = PreferenceKeys

    private let defaults: UserDefaults

    var themeMode: ThemeColorMode {
        didSet { defaults.set(themeMode.rawValue, forKey: Keys.themeMode) }
    }

    var customSeeds: CustomThemeSeeds {
        didSet {
            defaults.set(customSeeds.canvas, forKey: Keys.customCanvas)
            defaults.set(customSeeds.accent, forKey: Keys.customAccent)
        }
    }

    var customScheme: BuiltInColorScheme? {
        didSet {
            let value = customScheme.map { $0 == .dark ? "dark" : "light" }
            defaults.set(value, forKey: Keys.customScheme)
        }
    }

    var compactDensity: Bool {
        didSet { defaults.set(compactDensity, forKey: Keys.compactDensity) }
    }

    var highContrast: Bool {
        didSet { defaults.set(highContrast, forKey: Keys.highContrast) }
    }

    var reduceMotion: Bool {
        didSet { defaults.set(reduceMotion, forKey: Keys.reduceMotion) }
    }

    var accentSource: AccentSource {
        didSet { defaults.set(accentSource.rawValue, forKey: Keys.accentSource) }
    }

    var hapticsEnabled: Bool {
        didSet { defaults.set(hapticsEnabled, forKey: Keys.hapticsEnabled) }
    }

    var musicSpeed: Double {
        didSet { defaults.set(musicSpeed, forKey: Keys.musicSpeed) }
    }

    var podcastSpeed: Double {
        didSet { defaults.set(podcastSpeed, forKey: Keys.podcastSpeed) }
    }

    var podcastSkipBackSec: Double {
        didSet { defaults.set(podcastSkipBackSec, forKey: Keys.podcastSkipBack) }
    }

    var podcastSkipForwardSec: Double {
        didSet { defaults.set(podcastSkipForwardSec, forKey: Keys.podcastSkipForward) }
    }

    var crossfadeSeconds: Double {
        didSet { defaults.set(crossfadeSeconds, forKey: Keys.crossfadeSeconds) }
    }

    /// The tab bar's destinations, in order. Invalid or older choices resolve
    /// to the defaults through `TabBarPolicy`.
    var primaryTabs: [AppTabID] {
        didSet {
            if let data = try? JSONEncoder().encode(primaryTabs) {
                defaults.set(data, forKey: Keys.primaryTabs)
            }
        }
    }

    var largerTapTargets: Bool {
        didSet { defaults.set(largerTapTargets, forKey: Keys.largerTapTargets) }
    }

    // MARK: - Library Browsing

    /// The raw value of the Library tab's selected segment.
    var librarySegment: String {
        didSet { defaults.set(librarySegment, forKey: Keys.librarySegment) }
    }

    var librarySongsSort: LibrarySongsPolicy.Sort {
        didSet { defaults.set(librarySongsSort.rawValue, forKey: Keys.librarySongsSort) }
    }

    var librarySongsFilter: String {
        didSet { defaults.set(librarySongsFilter, forKey: Keys.librarySongsFilter) }
    }

    var libraryAlbumSort: AlbumBrowsePolicy.Sort {
        didSet { defaults.set(libraryAlbumSort.rawValue, forKey: Keys.libraryAlbumSort) }
    }

    var libraryAlbumFilter: String {
        didSet { defaults.set(libraryAlbumFilter, forKey: Keys.libraryAlbumFilter) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let modeRaw = defaults.string(forKey: Keys.themeMode) ?? ThemeColorMode.defaultMode.rawValue
        self.themeMode = ThemeColorMode(rawValue: modeRaw) ?? .defaultMode
        let canvas = defaults.string(forKey: Keys.customCanvas) ?? CustomThemeSeeds.default.canvas
        let accent = defaults.string(forKey: Keys.customAccent) ?? CustomThemeSeeds.default.accent
        self.customSeeds = CustomThemeColor.parseCustomColors(canvas: canvas, accent: accent) ?? .default
        let schemeRaw = defaults.string(forKey: Keys.customScheme)
        self.customScheme = schemeRaw == "dark" ? .dark : (schemeRaw == "light" ? .light : nil)
        self.compactDensity = defaults.bool(forKey: Keys.compactDensity)
        self.highContrast = defaults.bool(forKey: Keys.highContrast)
        self.reduceMotion = defaults.bool(forKey: Keys.reduceMotion)
        let accentRaw = defaults.string(forKey: Keys.accentSource) ?? AccentSource.builtInDefault.rawValue
        self.accentSource = AccentSource(rawValue: accentRaw) ?? .builtInDefault
        self.hapticsEnabled = defaults.object(forKey: Keys.hapticsEnabled) as? Bool ?? true
        let savedMusicSpeed = defaults.object(forKey: Keys.musicSpeed) as? Double ?? 1.0
        self.musicSpeed = (0.5...2.5).contains(savedMusicSpeed) ? savedMusicSpeed : 1.0
        let savedPodcastSpeed = defaults.object(forKey: Keys.podcastSpeed) as? Double ?? 1.0
        self.podcastSpeed = (0.5...3.0).contains(savedPodcastSpeed) ? savedPodcastSpeed : 1.0
        let back = defaults.object(forKey: Keys.podcastSkipBack) as? Double ?? PodcastPolicy.skipSeconds
        self.podcastSkipBackSec = max(5, min(90, back))
        let fwd = defaults.object(forKey: Keys.podcastSkipForward) as? Double ?? PodcastPolicy.skipSeconds
        self.podcastSkipForwardSec = max(5, min(90, fwd))
        self.crossfadeSeconds = defaults.object(forKey: Keys.crossfadeSeconds) as? Double ?? 0
        self.largerTapTargets = defaults.bool(forKey: Keys.largerTapTargets)
        self.librarySegment = defaults.string(forKey: Keys.librarySegment) ?? "overview"
        self.librarySongsSort = defaults.string(forKey: Keys.librarySongsSort)
            .flatMap(LibrarySongsPolicy.Sort.init(rawValue:)) ?? .recent
        self.librarySongsFilter = defaults.string(forKey: Keys.librarySongsFilter) ?? "all"
        self.libraryAlbumSort = defaults.string(forKey: Keys.libraryAlbumSort)
            .flatMap(AlbumBrowsePolicy.Sort.init(rawValue:)) ?? AlbumBrowsePolicy.defaultSort
        self.libraryAlbumFilter = defaults.string(forKey: Keys.libraryAlbumFilter) ?? ""

        let stored = defaults.data(forKey: Keys.primaryTabs)
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) }
        self.primaryTabs = TabBarPolicy.resolve(stored: stored)
    }

    func resetAppearanceDefaults() {
        themeMode = .defaultMode
        customSeeds = .default
        customScheme = nil
        accentSource = .builtInDefault
        compactDensity = false
        highContrast = false
        reduceMotion = false
        largerTapTargets = false
    }

    func resetTabBar() {
        primaryTabs = TabBarPolicy.defaults
    }
}
