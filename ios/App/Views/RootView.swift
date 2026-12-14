import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct RootView: View {
    private enum CompactTabSlot: Hashable {
        case tab(AppTabID)
        case more
    }

    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(PreferencesStore.self) private var preferences
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedTab: AppTabID = .home
    @State private var compactSlot: CompactTabSlot = .tab(.home)
    @State private var morePath = NavigationPath()
    @State private var hasPickedInitialTab = false
    @State private var showNowPlaying = false
    @State private var showConnect = false
    @State private var sidebarSelection: AppTabID? = .home
    @State private var deepLinkSheetDestination: AppDestination?

    var body: some View {
        Group {
            switch model.phase {
            case .checking:
                ProgressView().controlSize(.large)

            case .unpaired:
                PairingView()

            case let .paired(connection):
                pairedShell(connection: connection)
                    .sheet(isPresented: $showNowPlaying) { NowPlayingView() }
                    .sheet(isPresented: $showConnect) { ConnectSheet() }
                    .sheet(item: $deepLinkSheetDestination) { destination in
                        NavigationStack {
                            destination.destinationView()
                                .withAppNavigationDestinations()
                                .toolbar {
                                    ToolbarItem(placement: .cancellationAction) {
                                        Button(StationMessages.shell("common.close")) {
                                            deepLinkSheetDestination = nil
                                        }
                                    }
                                }
                        }
                    }
                    .onChange(of: player.current == nil && player.remoteControl.target == .local) { _, isIdle in
                        if isIdle { showNowPlaying = false }
                    }
                    .onChange(of: model.pendingDeepLink) { _, _ in
                        Task { await consumePendingDeepLink() }
                    }
                    .onChange(of: model.collection != nil) { _, hasCollection in
                        if hasCollection, model.pendingDeepLink != nil {
                            Task { await consumePendingDeepLink() }
                        }
                    }
            }
        }
        .environment(\.themeColorMode, preferences.themeMode)
        .environment(\.customThemeSeeds, preferences.customSeeds)
        .environment(\.customThemeScheme, preferences.customScheme)
        .environment(\.compactDensityOverride, preferences.compactDensity)
        .environment(\.highContrastOverride, preferences.highContrast)
        .environment(\.reduceMotionOverride, preferences.reduceMotion)
        .environment(\.largerTapTargetsOverride, preferences.largerTapTargets)
        .environment(\.designAccentSource, preferences.accentSource)
    }

    @ViewBuilder
    private func pairedShell(connection: ServerConnection) -> some View {
        Group {
            if horizontalSizeClass == .regular {
                splitLayout(connection: connection)
            } else {
                compactTabs(connection: connection)
            }
        }
        .onAppear {
            if !hasPickedInitialTab {
                hasPickedInitialTab = true
                let available = model.availableTabs
                if let first = preferences.primaryTabs.first(where: { available.contains($0) }) {
                    selectedTab = first
                    sidebarSelection = first
                } else {
                    selectedTab = available.first ?? .library
                    sidebarSelection = selectedTab
                }
            }
            selectCompactTab(selectedTab)
        }
        .onChange(of: selectedTab) { _, tab in
            selectCompactTab(tab)
        }
        .onChange(of: compactSlot) { _, slot in
            if case let .tab(tab) = slot, selectedTab != tab {
                selectedTab = tab
            }
        }
        .onChange(of: orderedCompactTabs) { _, tabs in
            let hasMore = tabs.count > 5
            let primary = hasMore ? Array(tabs.prefix(4)) : tabs
            if case let .tab(current) = compactSlot, !primary.contains(current) {
                selectCompactTab(current)
            }
        }
        .background {
            keyboardShortcutButtons
        }
        .task {
            await consumePendingDeepLink()
        }
    }

    private func consumePendingDeepLink() async {
        guard case .paired = model.phase, let target = model.pendingDeepLink else { return }
        switch target {
        case let .tab(tab):
            model.pendingDeepLink = nil
            if model.availableTabs.contains(tab) {
                selectedTab = tab
                sidebarSelection = tab
            }
        case .dj:
            model.pendingDeepLink = nil
            if model.availableTabs.contains(.dj) {
                selectedTab = .dj
                sidebarSelection = .dj
            }
        case let .entity(ref, title):
            model.pendingDeepLink = nil
            deepLinkSheetDestination = .entity(ref, title: title ?? ref)
        case let .playlist(ref, title):
            model.pendingDeepLink = nil
            let resolvedTitle = title ?? model.collection?.playlist(ref: ref)?.name ?? StationMessages.main("playlists.title")
            deepLinkSheetDestination = .playlist(ref, title: resolvedTitle)
        case let .playTrack(id):
            guard let tracks = model.collection?.items(for: "all-tracks").items else { return }
            model.pendingDeepLink = nil
            if let idx = tracks.firstIndex(where: { $0.trackID == id || $0.itemID == id || $0.id == id }) {
                do {
                    try await player.playCollection(tracks, startingAt: idx, title: StationMessages.shell("nav.library"))
                    showNowPlaying = true
                } catch {
                    Log.playback.error("Deep-link playTrack failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        case let .sharedTrack(capsule):
            model.pendingDeepLink = nil
            do {
                try await model.playSharedTrack(capsule)
                showNowPlaying = true
            } catch {
                Log.playback.error("Shared track deep link failed: \(error.localizedDescription, privacy: .public)")
            }
        case .invite, .pair:
            model.pendingDeepLink = nil
        }
    }

    private var orderedCompactTabs: [AppTabID] {
        let available = model.availableTabs
        let enabled = Set(available)
        var ordered = preferences.primaryTabs.filter { enabled.contains($0) }
        for tab in available where !ordered.contains(tab) {
            ordered.append(tab)
        }
        return ordered
    }

    private func selectCompactTab(_ tab: AppTabID) {
        let tabs = orderedCompactTabs
        if tabs.count <= 5 || tabs.prefix(4).contains(tab) {
            compactSlot = .tab(tab)
        } else {
            compactSlot = .more
            morePath = NavigationPath([tab])
        }
    }

    @ViewBuilder
    private func compactTabs(connection: ServerConnection) -> some View {
        let tabs = orderedCompactTabs
        let hasMore = tabs.count > 5
        let primarySlots = hasMore ? Array(tabs.prefix(4)) : tabs
        let overflowTabs = hasMore ? Array(tabs.dropFirst(4)) : []

        let content = TabView(selection: $compactSlot) {
            ForEach(primarySlots) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: CompactTabSlot.tab(tab)) {
                    NavigationStack {
                        tabRootView(tab, connection: connection)
                            .withAppNavigationDestinations()
                    }
                }
            }
            if hasMore {
                Tab(StationMessages.native("nav.more"), systemImage: "ellipsis", value: CompactTabSlot.more) {
                    NavigationStack(path: $morePath) {
                        List(overflowTabs) { tab in
                            NavigationLink(value: tab) {
                                Label(tab.title, systemImage: tab.systemImage)
                            }
                        }
                        .navigationTitle(StationMessages.native("nav.more"))
                        .navigationDestination(for: AppTabID.self) { tab in
                            tabRootView(tab, connection: connection)
                        }
                        .withAppNavigationDestinations()
                    }
                }
            }
        }

        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: player.hasActiveMiniPlayer) {
                miniPlayer
            }
        } else {
            content.tabViewBottomAccessory {
                if player.hasActiveMiniPlayer {
                    miniPlayer
                }
            }
        }
    }

    private func splitLayout(connection: ServerConnection) -> some View {
        NavigationSplitView {
            List(model.availableTabs, id: \.self, selection: $sidebarSelection) { tab in
                Label(tab.title, systemImage: tab.systemImage)
                    .tag(tab)
            }
            .navigationTitle("Soundsible")
        } detail: {
            let active = sidebarSelection ?? .home
            NavigationStack {
                tabRootView(active, connection: connection)
                    .withAppNavigationDestinations()
            }
        }
        .safeAreaInset(edge: .bottom) {
            if player.hasActiveMiniPlayer {
                miniPlayer
                    .background(.regularMaterial)
                    .overlay(alignment: .top) { Divider() }
            }
        }
    }

    @ViewBuilder
    private func tabRootView(_ tab: AppTabID, connection: ServerConnection) -> some View {
        switch tab {
        case .home:
            HomeScreen()
        case .discover:
            DiscoverScreen()
        case .library:
            LibraryScreen(sectionID: nil, title: connection.label)
        case .podcasts:
            PodcastsTabScreen()
                .id(model.podcastDirectoryOwner)
        case .dj:
            DjWorkspaceView()
        case .downloads:
            DownloadsSettingsView()
                .id(model.pairingGeneration)
        case .search:
            SearchScreen()
        case .settings:
            SettingsView()
        }
    }

    private var miniPlayer: some View {
        MiniPlayerBar(
            onTap: {
                if player.remoteControl.target == .local {
                    showNowPlaying = true
                } else {
                    showConnect = true
                }
            },
            onConnect: { showConnect = true }
        )
    }

    private var keyboardShortcutButtons: some View {
        Group {
            Button("") { player.toggle() }
                .keyboardShortcut(.space, modifiers: [])
            Button("") { player.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            Button("") { player.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
            Button("") {
                selectedTab = .search
                sidebarSelection = .search
            }
            .keyboardShortcut("f", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

struct MiniPlayerBar: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    let onTap: () -> Void
    let onConnect: () -> Void

    private var isRemote: Bool {
        player.remoteControl.target != .local
    }

    var body: some View {
        let resolved = player.resolvedCurrentDisplay(in: model.collection)
        let title = isRemote ? player.remoteDisplayTitle : resolved.title
        let subtitle = isRemote ? player.remoteDisplaySubtitle : (player.playbackError ?? resolved.artist)
        let artworkPath: MediaPath? = isRemote ? nil : resolved.artwork
        let playing = isRemote ? player.remoteIsPlaying : player.isPlaying

        HStack(spacing: 12) {
            Button(action: onTap) {
                HStack(spacing: 10) {
                    MediaArtwork(path: artworkPath, tier: .thumbnail, seed: title)
                        .frame(width: 32, height: 32)
                        .clipShape(.rect(cornerRadius: DesignTokens.radiusXs))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle((!isRemote && player.playbackError != nil) ? .red : .secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(StationMessages.shell("nowPlaying.panel.stage"))

            if model.capabilities.contains(.remote) {
                Button(action: onConnect) {
                    Image(systemName: isRemote ? "hifispeaker.and.homepod.fill" : "hifispeaker.and.homepod")
                        .font(.subheadline)
                        .foregroundStyle(isRemote ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StationMessages.shell("deviceSheet.title"))
            }

            Button {
                model.haptics.impact(.light)
                if isRemote {
                    Task {
                        _ = await player.sendRemoteCommand(name: playing ? "transport.pause" : "transport.play")
                    }
                } else {
                    player.toggle()
                }
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playing
                ? StationMessages.shell("common.pause")
                : StationMessages.shell("common.play"))

            Button {
                model.haptics.impact(.light)
                if isRemote {
                    Task { _ = await player.sendRemoteCommand(name: "transport.next") }
                } else {
                    player.next()
                }
            } label: {
                Image(systemName: "forward.fill").font(.title3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(StationMessages.shell("common.next"))
            .disabled(!isRemote && player.queue.upNext == nil)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
