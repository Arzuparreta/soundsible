import SoundsibleContract
import SoundsibleCore
import SwiftUI

struct RootView: View {
    private enum Destination: Hashable {
        case home, library, podcasts, search
    }

    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @State private var showNowPlaying = false
    @State private var selection: Destination?

    private var hasHome: Bool {
        if case .compatible = model.stationSession { return true }
        return false
    }

    private var selectedTab: Binding<Destination> {
        Binding {
            if let selection, (selection != .home || hasHome),
               (selection != .podcasts || model.podcastDirectoryOwner != nil),
               (selection != .search || model.capabilities.contains(.search)) {
                return selection
            }
            return hasHome ? .home : .library
        } set: { selection = $0 }
    }

    var body: some View {
        switch model.phase {
        case .checking:
            ProgressView().controlSize(.large)

        case .unpaired:
            PairingView()

        case let .paired(connection):
            tabs(connection: connection)
                .sheet(isPresented: $showNowPlaying) { NowPlayingView() }
                .onChange(of: player.current == nil) { _, isIdle in
                    if isIdle { showNowPlaying = false }
                }
        }
    }

    @ViewBuilder
    private func tabs(connection: ServerConnection) -> some View {
        if #available(iOS 26.1, *) {
            tabView(connection: connection)
                .tabViewBottomAccessory(isEnabled: player.current != nil) { miniPlayer }
        } else {
            tabView(connection: connection)
                .tabViewBottomAccessory {
                    if player.current != nil { miniPlayer }
                }
        }
    }

    private var miniPlayer: some View {
        MiniPlayerBar { showNowPlaying = true }
    }

    private func tabView(connection: ServerConnection) -> some View {
        TabView(selection: selectedTab) {
            if hasHome {
                Tab(StationMessages.shell("nav.home"), systemImage: "house", value: .home) {
                    contentTab(.home)
                }
            }
            Tab(StationMessages.shell("nav.library"), systemImage: "music.note.list", value: .library) {
                NavigationStack {
                    BrowseView(itemID: nil, title: connection.label)
                        .navigationDestination(for: ContentPageScreen.Destination.self) {
                            ContentPageScreen(destination: $0)
                        }
                }
            }
            if let owner = model.podcastDirectoryOwner {
                Tab(StationMessages.main("nav.podcasts"), systemImage: "mic", value: .podcasts) {
                    contentTab(.podcasts).id(owner)
                }
            }
            if model.capabilities.contains(.search) {
                Tab(model.capabilities.contains(.discoveryPages) ? StationMessages.shell("nav.search") : "Search",
                    systemImage: "magnifyingglass", value: .search) {
                    contentTab(.search)
                }
            }
        }
    }

    private func contentTab(_ destination: ContentPageScreen.Destination) -> some View {
        NavigationStack {
            ContentPageScreen(destination: destination)
                .navigationDestination(for: ContentPageScreen.Destination.self) {
                    ContentPageScreen(destination: $0)
                }
        }
    }
}

/// The strip above the tab bar. Tapping it opens the full player.
struct MiniPlayerBar: View {
    @Environment(PlayerModel.self) private var player
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTap) {
                HStack(spacing: 10) {
                    MediaArtwork(path: player.current?.artworkURL)
                        .frame(width: 32, height: 32)
                        .clipShape(.rect(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(player.current?.title ?? "")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(player.playbackError ?? player.current?.artist ?? "")
                            .font(.caption)
                            .foregroundStyle(player.playbackError == nil ? Color.secondary : .red)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Now Playing")

            Button {
                player.toggle()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill").font(.title3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Next Track")
            .disabled(player.queue.upNext == nil)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
