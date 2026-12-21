import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player
    @Environment(PreferencesStore.self) private var preferences
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedTab: AppTabID = .home
    @State private var hasPickedInitialTab = false
    @State private var showNowPlaying = false
    @State private var showConnect = false
    @State private var deepLinkSheetDestination: Route?

    var body: some View {
        Group {
            switch model.session.phase {
            case .checking:
                ProgressView().controlSize(.large)

            case .unpaired:
                PairingView()

            case let .paired(connection):
                pairedShell(connection: connection)
                    .sheet(isPresented: $showNowPlaying) { NowPlayingView() }
                    .background {
                        Color.clear.sheet(isPresented: $showConnect) { ConnectSheet() }
                    }
                    .background {
                        Color.clear.sheet(item: $deepLinkSheetDestination) { destination in
                            NavigationStack {
                                RouteDestination(route: destination)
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
                    }
                    .onChange(of: player.current == nil && !player.dj.isActive && player.remote.control.target == .local) { _, isIdle in
                        if isIdle { showNowPlaying = false }
                    }
                    .onChange(of: model.deepLinks.pendingDeepLink) { _, _ in
                        Task { await consumePendingDeepLink() }
                    }
                    .onChange(of: model.collectionStore.collection != nil) { _, hasCollection in
                        if hasCollection, model.deepLinks.pendingDeepLink != nil {
                            Task { await consumePendingDeepLink() }
                        }
                    }
            }
        }
        .soundsibleTheme()
        .modifier(ThemeChromeSync())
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
                splitLayout
            } else {
                compactTabs
            }
        }
        .onAppear {
            if !hasPickedInitialTab {
                hasPickedInitialTab = true
                selectedTab = barTabs.first ?? .library
            }
            keepSelectionInBar()
        }
        .onChange(of: barTabs) { _, _ in keepSelectionInBar() }
        .onChange(of: horizontalSizeClass) { _, _ in keepSelectionInBar() }
        .background {
            keyboardShortcutButtons
        }
        .task {
            await consumePendingDeepLink()
        }
    }

    /// The tab bar's destinations as the station allows them.
    private var barTabs: [AppTabID] {
        TabBarPolicy.bar(preferred: preferences.primaryTabs, available: model.session.availableTabs)
    }

    /// The sidebar lists the bar first, then everything else the station offers.
    private var sidebarTabs: [AppTabID] {
        let bar = barTabs
        return bar + model.session.availableTabs.filter { !bar.contains($0) }
    }

    /// The compact layout can only show what is in the bar.
    private func keepSelectionInBar() {
        guard horizontalSizeClass != .regular else { return }
        let bar = barTabs
        if !bar.contains(selectedTab), let first = bar.first {
            selectedTab = first
        }
    }

    /// Opens a destination: selects it when this layout can show it, and
    /// presents it over the current tab otherwise.
    private func open(_ tab: AppTabID) {
        guard model.session.availableTabs.contains(tab) else { return }
        if horizontalSizeClass == .regular || barTabs.contains(tab) {
            selectedTab = tab
        } else {
            deepLinkSheetDestination = .destination(tab)
        }
    }

    private func consumePendingDeepLink() async {
        guard case .paired = model.session.phase, let target = model.deepLinks.pendingDeepLink else { return }
        switch target {
        case let .tab(tab):
            model.deepLinks.pendingDeepLink = nil
            open(tab)
        case .dj:
            model.deepLinks.pendingDeepLink = nil
            if model.session.canUseDj {
                deepLinkSheetDestination = .djWorkspace
            }
        case let .entity(ref, title):
            model.deepLinks.pendingDeepLink = nil
            deepLinkSheetDestination = .page(ref, title: title ?? ref)
        case let .playlist(ref, title):
            model.deepLinks.pendingDeepLink = nil
            let resolvedTitle = title ?? model.collectionStore.collection?.playlist(ref: ref)?.name ?? StationMessages.main("playlists.title")
            deepLinkSheetDestination = .playlist(ref, title: resolvedTitle)
        case let .playTrack(id):
            guard let tracks = model.collectionStore.collection?.items(in: .allTracks).items else { return }
            model.deepLinks.pendingDeepLink = nil
            if let idx = tracks.firstIndex(where: { $0.trackID == id || $0.itemID == id || $0.id == id }) {
                do {
                    try await player.playCollection(tracks, startingAt: idx, title: StationMessages.shell("nav.library"))
                    showNowPlaying = true
                } catch {
                    Log.playback.error("Deep-link playTrack failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        case let .sharedTrack(capsule):
            model.deepLinks.pendingDeepLink = nil
            do {
                try await model.playSharedTrack(capsule)
                showNowPlaying = true
            } catch {
                Log.playback.error("Shared track deep link failed: \(error.localizedDescription, privacy: .public)")
            }
        case .invite, .pair:
            model.deepLinks.pendingDeepLink = nil
        }
    }

    @ViewBuilder
    private var compactTabs: some View {
        let content = TabView(selection: $selectedTab) {
            ForEach(barTabs) { tab in
                Tab(value: tab) {
                    NavigationStack {
                        TabDestinationView(tab: tab)
                            .withAppNavigationDestinations()
                    }
                } label: {
                    Label {
                        Text(tab.title)
                    } icon: {
                        TabGlyphView(glyph: tab.glyph)
                    }
                }
            }
        }
        Group {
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
        // Rebuild TabView and its accessory together when committed tab layout changes.
        .id(barTabs)
    }

    private var splitLayout: some View {
        NavigationSplitView {
            List(
                sidebarTabs,
                id: \.self,
                selection: Binding<AppTabID?>(
                    get: { selectedTab },
                    set: { if let tab = $0 { selectedTab = tab } }
                )
            ) { tab in
                Label {
                    Text(tab.title)
                } icon: {
                    TabGlyphView(glyph: tab.glyph)
                }
                .tag(tab)
            }
            .navigationTitle("Soundsible")
        } detail: {
            NavigationStack {
                TabDestinationView(tab: selectedTab)
                    .withAppNavigationDestinations()
            }
            .id(selectedTab)
        }
        .safeAreaInset(edge: .bottom) {
            if player.hasActiveMiniPlayer {
                miniPlayer
                    .background(.regularMaterial)
                    .overlay(alignment: .top) { Divider() }
            }
        }
    }

    private var miniPlayer: some View {
        MiniPlayerBar(
            onTap: {
                if player.remote.control.target == .local {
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
                open(.search)
            }
            .keyboardShortcut("f", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}
