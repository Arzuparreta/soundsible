import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The settings index: native grouped rows in the web's section order.
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(OfflineStore.self) private var offline

    @State private var query = ""

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        List {
            let q = trimmedQuery
            let groups = SettingsIndex(session: app.session, offline: offline).groups.map { group in
                SettingsIndexGroup(title: group.title, items: group.items.filter { $0.matches(q) })
            }
            let totalMatches = groups.reduce(0) { $0 + $1.items.count }

            if !q.isEmpty {
                if totalMatches == 0 {
                    SettingsSearchEmpty(query: q)
                } else {
                    SettingsSection {
                        SettingsCaptionRow(
                            totalMatches == 1
                                ? StationMessages.shell("settings.searchCountOne")
                                : StationMessages.shell("settings.searchCount", params: ["count": "\(totalMatches)"])
                        )
                    }
                }
            }

            ForEach(groups.filter { !$0.items.isEmpty }) { group in
                SettingsSection(group.title) {
                    ForEach(group.items) { item in
                        NavigationLink {
                            destination(for: item.route)
                        } label: {
                            SettingsIndexRow(item: item)
                        }
                    }
                }
            }
        }
        .settingsScreen(StationMessages.shell("settings.title"))
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: Text(StationMessages.native("settings.searchPlaceholder"))
        )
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
                    .id(app.session.pairingGeneration)
            }
        case .downloads:
            DownloadsSettingsView()
                .id(app.session.pairingGeneration)
        case .maintenance:
            LibraryMaintenanceView()
        case .migration:
            MigrationSettingsView()
        case .system:
            StationSystemView()
        }
    }
}

private struct SettingsSearchEmpty: View {
    let query: String

    var body: some View {
        ContentUnavailableView(
            StationMessages.shell("settings.searchNoResults", params: ["query": query]),
            systemImage: "magnifyingglass"
        )
        .listRowBackground(Color.clear)
    }
}

/// One index row: a toned glyph tile, the title and what it holds, and a
/// value when the row has one. The list draws the chevron.
struct SettingsIndexRow: View {
    let item: SettingsIndexItem
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.density.spaceMd) {
            SettingsGlyphTile(glyph: item.glyph, tone: item.tone)
            VStack(alignment: .leading, spacing: theme.density.space2xs) {
                Text(item.title).themedFont(.title, weight: .medium, ink: .primary)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).themedFont(.label, ink: .secondary).lineLimit(2)
                }
            }
            Spacer(minLength: theme.density.spaceSm)
            if let badge = item.badge {
                Text(badge).themedFont(.body, ink: .secondary)
            }
        }
        .settingsRowChrome()
    }
}

/// The web's `catIcon`: the glyph on a plate washed in the section's tone.
struct SettingsGlyphTile: View {
    let glyph: SettingsGlyph
    let tone: SettingsTone
    @Environment(\.theme) private var theme

    private var colors: (ink: Color, wash: Color) {
        let palette = theme.palette
        switch tone {
        case .accent: return (theme.accentInk.swiftUIColor, theme.accent.withOpacity(0.18).swiftUIColor)
        case .info: return (palette.info.swiftUIColor, palette.info.withOpacity(0.22).swiftUIColor)
        case .success: return (palette.success.swiftUIColor, palette.success.withOpacity(0.18).swiftUIColor)
        case .warning: return (palette.warning.swiftUIColor, palette.warning.withOpacity(0.18).swiftUIColor)
        case .neutral: return (palette.inkSecondary.swiftUIColor, palette.bgActive.swiftUIColor)
        }
    }

    var body: some View {
        let side = theme.density.iconMd + theme.density.spaceMd
        ZStack {
            RoundedRectangle(cornerRadius: DesignTokens.radiusSm, style: .continuous).fill(colors.wash)
            Group {
                switch glyph {
                case let .icon(icon):
                    IconView(icon, size: theme.density.iconMd)
                default:
                    SVGGlyph(parts: glyph.parts ?? [], size: theme.density.iconMd)
                }
            }
            .foregroundStyle(colors.ink)
        }
        .frame(width: side, height: side)
    }
}
