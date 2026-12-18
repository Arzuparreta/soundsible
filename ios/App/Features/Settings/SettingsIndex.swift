import SoundsibleContract
import SoundsibleCore
import SwiftUI

/// Where a settings row leads.
enum SettingsRoute: String, Hashable, Identifiable {
    case account, users, devices, scrobbling, subsonic, playback, appearance, discovery
    case offline, downloads, maintenance, migration, system

    var id: String { rawValue }
}

/// How the tile behind a glyph is tinted, as the web's `data-tone`.
enum SettingsTone {
    case accent, info, success, warning, neutral
}

struct SettingsIndexItem: Identifiable {
    let route: SettingsRoute
    let title: String
    let subtitle: String
    let glyph: SettingsGlyph
    let tone: SettingsTone
    let badge: String?
    let keywords: [String]

    var id: SettingsRoute { route }

    func matches(_ query: String) -> Bool {
        if query.isEmpty { return true }
        if title.localizedCaseInsensitiveContains(query) { return true }
        if subtitle.localizedCaseInsensitiveContains(query) { return true }
        return keywords.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

struct SettingsIndexGroup: Identifiable {
    let title: String
    let items: [SettingsIndexItem]

    var id: String { title }
}

/// The settings index in the web's order: preferences, then library and
/// system, then the account. Which rows exist follows what the station allows.
@MainActor
struct SettingsIndex {
    let session: StationSessionStore
    let offline: OfflineStore

    var groups: [SettingsIndexGroup] {
        [
            SettingsIndexGroup(title: StationMessages.shell("settings.group.preferences"), items: preferences),
            SettingsIndexGroup(title: StationMessages.shell("settings.group.system"), items: system),
            SettingsIndexGroup(title: StationMessages.shell("settings.group.you"), items: you),
        ]
    }

    private func shell(_ key: String) -> String { StationMessages.shell(key) }

    private var preferences: [SettingsIndexItem] {
        var items = [
            SettingsIndexItem(
                route: .playback,
                title: shell("settings.playback"),
                subtitle: shell("settings.blurb.playback"),
                glyph: .playback,
                tone: .accent,
                badge: nil,
                keywords: [
                    shell("settings.searchAliases.autoplay"),
                    shell("settings.volumeLevelingSearch"),
                    shell("settings.djMixingSearch"),
                    shell("settings.searchAliases.haptics"),
                ]
            ),
            SettingsIndexItem(
                route: .appearance,
                title: shell("settings.appearance"),
                subtitle: shell("settings.blurb.appearance"),
                glyph: .appearance,
                tone: .info,
                badge: nil,
                keywords: [
                    shell("settings.searchAliases.theme"),
                    shell("settings.searchAliases.highContrast"),
                    shell("settings.searchAliases.interfaceSize"),
                    shell("settings.searchAliases.bottomBar"),
                ]
            ),
        ]
        // The "Tab bar" row belongs here, right after Appearance, where the
        // web's bottom navigation settings sit.
        if session.discoverySettingsScope != nil || session.podcastDirectoryScope != nil || session.searchHistoryOwner != nil {
            items.append(
                SettingsIndexItem(
                    route: .discovery,
                    title: shell("settings.discovery"),
                    subtitle: shell("settings.learnActivityNote"),
                    glyph: .icon(.similarMusic),
                    tone: .success,
                    badge: nil,
                    keywords: [
                        shell("settings.searchAliases.learnActivity"),
                        shell("settings.searchAliases.searchHistory"),
                        StationMessages.main("nav.podcasts"),
                    ]
                )
            )
        }
        return items
    }

    private var system: [SettingsIndexItem] {
        var items: [SettingsIndexItem] = []

        if session.capabilities.contains(.libraryMaintenance) {
            items.append(
                SettingsIndexItem(
                    route: .maintenance,
                    title: shell("settings.libraryCard"),
                    subtitle: shell("settings.blurb.library"),
                    glyph: .library,
                    tone: .warning,
                    badge: nil,
                    keywords: [shell("settings.searchAliases.rescan")]
                )
            )
        }
        if session.capabilities.contains(.libraryMigration) {
            items.append(
                SettingsIndexItem(
                    route: .migration,
                    title: StationMessages.main("migrate.title"),
                    subtitle: shell("settings.importNote"),
                    glyph: .icon(.open),
                    tone: .warning,
                    badge: nil,
                    keywords: [shell("settings.searchAliases.import")]
                )
            )
        }
        if let owner = offline.owner, !owner.isEmpty {
            items.append(
                SettingsIndexItem(
                    route: .offline,
                    title: StationMessages.native("offline.title"),
                    subtitle: StationMessages.native("offline.storageUsed"),
                    glyph: .icon(.pin),
                    tone: .info,
                    badge: AppFormatters.bytes(offline.usedBytes),
                    keywords: [StationMessages.native("offline.limit")]
                )
            )
        }
        if session.capabilities.contains(.downloadQueue) || session.downloaderPreferencesScope != nil {
            items.append(
                SettingsIndexItem(
                    route: .downloads,
                    title: shell("settings.downloads"),
                    subtitle: shell("settings.blurb.downloads"),
                    glyph: .icon(.download),
                    tone: .info,
                    badge: nil,
                    keywords: [shell("settings.searchAliases.quality")]
                )
            )
        }
        items.append(
            SettingsIndexItem(
                route: .devices,
                title: shell("settings.devices"),
                subtitle: shell("settings.blurb.devices"),
                glyph: .devices,
                tone: .neutral,
                badge: nil,
                keywords: [shell("settings.searchAliases.deviceName"), shell("settings.searchAliases.pairedDevices")]
            )
        )
        if session.capabilities.contains(.subsonicAccess) {
            items.append(
                SettingsIndexItem(
                    route: .subsonic,
                    title: StationMessages.main("subsonic.title"),
                    subtitle: shell("settings.blurb.subsonic"),
                    glyph: .subsonic,
                    tone: .info,
                    badge: nil,
                    keywords: ["Subsonic", "OpenSubsonic"]
                )
            )
        }
        if session.capabilities.contains(.scrobbling) {
            items.append(
                SettingsIndexItem(
                    route: .scrobbling,
                    title: shell("scrobbling.title"),
                    subtitle: shell("settings.blurb.scrobbling"),
                    glyph: .scrobbling,
                    tone: .accent,
                    badge: nil,
                    keywords: [shell("settings.searchAliases.scrobbling")]
                )
            )
        }
        items.append(
            SettingsIndexItem(
                route: .system,
                title: shell("settings.about"),
                subtitle: shell("settings.blurb.about"),
                glyph: .icon(.info),
                tone: .neutral,
                badge: AppFormatters.appVersion,
                keywords: [shell("settings.searchAliases.version")]
            )
        )
        return items
    }

    private var you: [SettingsIndexItem] {
        var items = [
            SettingsIndexItem(
                route: .account,
                title: shell("account.title"),
                subtitle: session.stationAccount.map { "\($0.displayName) (@\($0.username))" } ?? shell("settings.blurb.account"),
                glyph: .account,
                tone: .accent,
                badge: nil,
                keywords: [shell("settings.searchAliases.password"), shell("settings.searchAliases.signOut")]
            )
        ]
        if session.isAdmin {
            items.append(
                SettingsIndexItem(
                    route: .users,
                    title: shell("users.title"),
                    subtitle: shell("settings.blurb.users"),
                    glyph: .users,
                    tone: .info,
                    badge: nil,
                    keywords: [shell("settings.searchAliases.users")]
                )
            )
        }
        return items
    }
}
