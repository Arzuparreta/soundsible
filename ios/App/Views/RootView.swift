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
                            deepLinkDestinationView(destination)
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
                let available = availableTabs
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

    @ViewBuilder
    private func deepLinkDestinationView(_ destination: AppDestination) -> some View {
        switch destination {
        case let .entity(ref, title):
            EntityPageScreen(ref: ref, fallbackTitle: title)
        case let .playlist(ref, title):
            LibraryScreen(sectionID: ref, title: title)
        case let .librarySection(id, title):
            LibraryScreen(sectionID: id, title: title)
        case .djWorkspace:
            DjWorkspaceView()
        case .settings:
            SettingsView()
        }
    }

    private func consumePendingDeepLink() async {
        guard case .paired = model.phase, let target = model.pendingDeepLink else { return }
        switch target {
        case let .tab(tab):
            model.pendingDeepLink = nil
            if availableTabs.contains(tab) {
                selectedTab = tab
                sidebarSelection = tab
            }
        case .dj:
            model.pendingDeepLink = nil
            if availableTabs.contains(.dj) {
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

    private var availableTabs: [AppTabID] {
        var result: [AppTabID] = []
        result.append(.home)
        if model.capabilities.contains(.discoveryPages) {
            result.append(.discover)
        }
        result.append(.library)
        if model.podcastDirectoryOwner != nil {
            result.append(.podcasts)
        }
        if model.canUseDj {
            result.append(.dj)
        }
        if model.capabilities.contains(.downloadQueue) {
            result.append(.downloads)
        }
        if model.searchHistoryOwner != nil {
            result.append(.search)
        }
        result.append(.settings)
        return result
    }

    private var orderedCompactTabs: [AppTabID] {
        let enabled = Set(availableTabs)
        var ordered = preferences.primaryTabs.filter { enabled.contains($0) }
        for tab in availableTabs where !ordered.contains(tab) {
            ordered.append(tab)
        }
        return ordered
    }

    private var showsMiniPlayer: Bool {
        if player.remoteControl.target != .local {
            return player.remoteControl.watchedState?.track != nil
                || player.remoteControl.targetDevice?.playing != nil
        }
        return player.current != nil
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
                Tab(tabTitle(tab), systemImage: tabIcon(tab), value: CompactTabSlot.tab(tab)) {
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
                                Label(tabTitle(tab), systemImage: tabIcon(tab))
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
            content.tabViewBottomAccessory(isEnabled: showsMiniPlayer) {
                miniPlayer
            }
        } else {
            content.tabViewBottomAccessory {
                if showsMiniPlayer {
                    miniPlayer
                }
            }
        }
    }

    private func splitLayout(connection: ServerConnection) -> some View {
        NavigationSplitView {
            List(availableTabs, id: \.self, selection: $sidebarSelection) { tab in
                Label(tabTitle(tab), systemImage: tabIcon(tab))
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
            if showsMiniPlayer {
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

    private func tabTitle(_ tab: AppTabID) -> String {
        switch tab {
        case .home: StationMessages.shell("nav.home")
        case .discover: StationMessages.native("nav.discover")
        case .library: StationMessages.shell("nav.library")
        case .podcasts: StationMessages.main("nav.podcasts")
        case .dj: StationMessages.native("nav.dj")
        case .downloads: StationMessages.native("nav.downloads")
        case .search: StationMessages.native("nav.search")
        case .settings: StationMessages.shell("nav.settings")
        }
    }

    private func tabIcon(_ tab: AppTabID) -> String {
        switch tab {
        case .home: "house"
        case .discover: "sparkles"
        case .library: "music.note.list"
        case .podcasts: "mic"
        case .dj: "wand.and.stars"
        case .downloads: "arrow.down.circle"
        case .search: "magnifyingglass"
        case .settings: "gearshape"
        }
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

    private var displayTitle: String {
        if isRemote {
            return player.remoteControl.watchedState?.track?.title
                ?? player.remoteControl.targetDevice?.playing?.track.title
                ?? player.remoteControl.targetDevice?.deviceName
                ?? StationMessages.shell("deviceSheet.fallbackDevice")
        }
        return player.current?.title ?? ""
    }

    private var displaySubtitle: String {
        if isRemote {
            let artist = player.remoteControl.watchedState?.track?.artist
                ?? player.remoteControl.targetDevice?.playing?.track.artist
                ?? ""
            let device = player.remoteControl.targetDevice?.deviceName ?? ""
            if !device.isEmpty {
                return StationMessages.native("connect.controllingRemote", params: ["device": device])
                    + (artist.isEmpty ? "" : " · \(artist)")
            }
            return artist
        }
        return player.playbackError ?? player.current?.artist ?? ""
    }

    private var artworkPath: String? {
        if isRemote { return nil }
        return player.current?.artworkURL
    }

    private var remoteIsPlaying: Bool {
        player.remoteControl.watchedState?.isPlaying
            ?? player.remoteControl.targetDevice?.playing?.isPlaying
            ?? false
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTap) {
                HStack(spacing: 10) {
                    MediaArtwork(path: artworkPath, tier: .thumbnail, seed: displayTitle)
                        .frame(width: 32, height: 32)
                        .clipShape(.rect(cornerRadius: 6))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayTitle)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(displaySubtitle)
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
                        _ = await player.sendRemoteCommand(name: remoteIsPlaying ? "transport.pause" : "transport.play")
                    }
                } else {
                    player.toggle()
                }
            } label: {
                let playing = isRemote ? remoteIsPlaying : player.isPlaying
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel((isRemote ? remoteIsPlaying : player.isPlaying)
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
