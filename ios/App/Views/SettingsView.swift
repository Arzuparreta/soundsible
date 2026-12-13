import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct SettingsView: View {
    private enum SettingsRoute: String, Hashable, Identifiable {
        case account
        case users
        case devices
        case scrobbling
        case subsonic
        case playback
        case appearance
        case discovery
        case offline
        case downloads
        case maintenance
        case migration
        case system

        var id: String { rawValue }
    }

    private struct Item: Identifiable {
        let route: SettingsRoute
        let title: String
        let subtitle: String
        let systemImage: String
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

    @Environment(AppModel.self) private var model
    @Environment(OfflineStore.self) private var offline

    @State private var query = ""

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        List {
            let q = trimmedQuery
            let account = accountItems.filter { $0.matches(q) }
            let playback = playbackItems.filter { $0.matches(q) }
            let system = systemItems.filter { $0.matches(q) }
            let totalMatches = account.count + playback.count + system.count

            if !q.isEmpty {
                if totalMatches == 0 {
                    ContentUnavailableView(
                        StationMessages.shell("settings.searchNoResults", params: ["query": q]),
                        systemImage: "magnifyingglass"
                    )
                } else {
                    Section {
                        Text(
                            totalMatches == 1
                                ? StationMessages.shell("settings.searchCountOne")
                                : StationMessages.shell("settings.searchCount", params: ["count": "\(totalMatches)"])
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            if !account.isEmpty {
                Section(StationMessages.native("settings.groupAccount")) {
                    ForEach(account) { row($0) }
                }
            }

            if !playback.isEmpty {
                Section(StationMessages.native("settings.groupPlayback")) {
                    ForEach(playback) { row($0) }
                }
            }

            if !system.isEmpty {
                Section(StationMessages.native("settings.groupSystem")) {
                    ForEach(system) { row($0) }
                }
            }
        }
        .navigationTitle(StationMessages.shell("settings.title"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: Text(StationMessages.native("settings.searchPlaceholder"))
        )
    }

    private func row(_ item: Item) -> some View {
        NavigationLink {
            destination(for: item.route)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(item.title)
                        Spacer()
                        if let badge = item.badge {
                            Text(badge)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            } icon: {
                Image(systemName: item.systemImage)
            }
        }
    }

    @ViewBuilder
    private func destination(for route: SettingsRoute) -> some View {
        switch route {
        case .account:
            AccountSettingsView()
        case .users:
            UsersInvitesAdminView()
        case .devices:
            DevicesSettingsView()
        case .scrobbling:
            ScrobbleSettingsView()
        case .subsonic:
            SubsonicSettingsView()
        case .playback:
            PlaybackSettingsView()
        case .appearance:
            AppearanceSettingsView()
        case .discovery:
            DiscoveryPodcastSettingsView()
        case .offline:
            if let owner = offline.owner {
                OfflineStorageSettingsView(owner: owner)
                    .id(model.pairingGeneration)
            }
        case .downloads:
            DownloadsSettingsView()
                .id(model.pairingGeneration)
        case .maintenance:
            LibraryMaintenanceView()
        case .migration:
            MigrationSettingsView()
        case .system:
            StationSystemView()
        }
    }

    private var accountItems: [Item] {
        var items: [Item] = [
            Item(
                route: .account,
                title: StationMessages.shell("account.title"),
                subtitle: model.stationAccount.map { "\($0.displayName) (@\($0.username))" }
                    ?? StationMessages.shell("settings.blurb.account"),
                systemImage: "person.crop.circle",
                badge: nil,
                keywords: [
                    StationMessages.shell("settings.searchAliases.password"),
                    StationMessages.shell("settings.searchAliases.signOut"),
                ]
            ),
            Item(
                route: .devices,
                title: StationMessages.shell("settings.devices"),
                subtitle: StationMessages.shell("settings.blurb.devices"),
                systemImage: "iphone.and.arrow.forward",
                badge: nil,
                keywords: [
                    StationMessages.shell("settings.searchAliases.deviceName"),
                    StationMessages.shell("settings.searchAliases.pairedDevices"),
                ]
            ),
        ]

        if model.isAdmin {
            items.insert(
                Item(
                    route: .users,
                    title: StationMessages.shell("users.title"),
                    subtitle: StationMessages.shell("settings.blurb.users"),
                    systemImage: "person.2",
                    badge: nil,
                    keywords: [StationMessages.shell("settings.searchAliases.users")]
                ),
                at: 1
            )
        }

        if model.capabilities.contains(.scrobbling) {
            items.append(
                Item(
                    route: .scrobbling,
                    title: StationMessages.shell("scrobbling.title"),
                    subtitle: StationMessages.shell("settings.blurb.scrobbling"),
                    systemImage: "arrow.triangle.2.circlepath",
                    badge: nil,
                    keywords: [StationMessages.shell("settings.searchAliases.scrobbling")]
                )
            )
        }

        if model.capabilities.contains(.subsonicAccess) {
            items.append(
                Item(
                    route: .subsonic,
                    title: StationMessages.main("subsonic.title"),
                    subtitle: StationMessages.shell("settings.blurb.subsonic"),
                    systemImage: "server.rack",
                    badge: nil,
                    keywords: ["Subsonic", "OpenSubsonic"]
                )
            )
        }

        return items
    }

    private var playbackItems: [Item] {
        var items: [Item] = [
            Item(
                route: .playback,
                title: StationMessages.shell("settings.playback"),
                subtitle: StationMessages.shell("settings.blurb.playback"),
                systemImage: "play.circle",
                badge: nil,
                keywords: [
                    StationMessages.shell("settings.searchAliases.autoplay"),
                    StationMessages.shell("settings.volumeLevelingSearch"),
                    StationMessages.shell("settings.djMixingSearch"),
                    StationMessages.shell("settings.searchAliases.haptics"),
                ]
            ),
            Item(
                route: .appearance,
                title: StationMessages.shell("settings.appearance"),
                subtitle: StationMessages.shell("settings.blurb.appearance"),
                systemImage: "paintbrush",
                badge: nil,
                keywords: [
                    StationMessages.shell("settings.searchAliases.theme"),
                    StationMessages.shell("settings.searchAliases.highContrast"),
                    StationMessages.shell("settings.searchAliases.interfaceSize"),
                    StationMessages.shell("settings.searchAliases.bottomBar"),
                ]
            ),
        ]

        if model.discoverySettingsOwner != nil || model.podcastDirectoryOwner != nil || model.searchHistoryOwner != nil {
            items.append(
                Item(
                    route: .discovery,
                    title: StationMessages.shell("settings.discovery"),
                    subtitle: StationMessages.shell("settings.learnActivityNote"),
                    systemImage: "sparkles",
                    badge: nil,
                    keywords: [
                        StationMessages.shell("settings.searchAliases.learnActivity"),
                        StationMessages.shell("settings.searchAliases.searchHistory"),
                        StationMessages.main("nav.podcasts"),
                    ]
                )
            )
        }

        return items
    }

    private var systemItems: [Item] {
        var items: [Item] = []

        if let owner = offline.owner, !owner.isEmpty {
            items.append(
                Item(
                    route: .offline,
                    title: StationMessages.native("offline.title"),
                    subtitle: StationMessages.native("offline.storageUsed"),
                    systemImage: "arrow.down.circle.dotted",
                    badge: Self.bytes(offline.usedBytes),
                    keywords: [StationMessages.native("offline.limit")]
                )
            )
        }

        if model.capabilities.contains(.downloadQueue) || model.downloaderPreferencesOwner != nil {
            items.append(
                Item(
                    route: .downloads,
                    title: StationMessages.shell("settings.downloads"),
                    subtitle: StationMessages.shell("settings.blurb.downloads"),
                    systemImage: "square.and.arrow.down",
                    badge: nil,
                    keywords: [StationMessages.shell("settings.searchAliases.quality")]
                )
            )
        }

        if model.capabilities.contains(.libraryMaintenance) {
            items.append(
                Item(
                    route: .maintenance,
                    title: StationMessages.shell("settings.libraryCard"),
                    subtitle: StationMessages.shell("settings.blurb.library"),
                    systemImage: "wrench.and.screwdriver",
                    badge: nil,
                    keywords: [StationMessages.shell("settings.searchAliases.rescan")]
                )
            )
        }

        if model.capabilities.contains(.libraryMigration) {
            items.append(
                Item(
                    route: .migration,
                    title: StationMessages.main("migrate.title"),
                    subtitle: StationMessages.shell("settings.importNote"),
                    systemImage: "tray.and.arrow.down",
                    badge: nil,
                    keywords: [StationMessages.shell("settings.searchAliases.import")]
                )
            )
        }

        items.append(
            Item(
                route: .system,
                title: StationMessages.shell("settings.about"),
                subtitle: StationMessages.shell("settings.blurb.about"),
                systemImage: "info.circle",
                badge: Self.appVersion,
                keywords: [StationMessages.shell("settings.searchAliases.version")]
            )
        )

        return items
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}
