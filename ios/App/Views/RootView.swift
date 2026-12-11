import SoundsibleContract
import SoundsibleCore
import SwiftUI

struct RootView: View {
    private enum Destination: Hashable {
        case home, library, search
    }

    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @State private var showNowPlaying = false
    @State private var selection = Destination.library

    var body: some View {
        switch model.phase {
        case .checking:
            ProgressView().controlSize(.large)

        case .unpaired:
            PairingView()

        case let .paired(connection):
            TabView(selection: $selection) {
                if case .compatible = model.stationSession {
                    Tab(StationMessages.shell("nav.home"), systemImage: "house", value: .home) {
                        contentTab(.home)
                    }
                }
                Tab(StationMessages.shell("nav.library"), systemImage: "music.note.list", value: .library) {
                    NavigationStack {
                        BrowseView(itemID: nil, title: connection.label)
                    }
                }
                if model.capabilities.contains(.search) {
                    Tab("Search", systemImage: "magnifyingglass", value: .search) {
                        contentTab(.search)
                    }
                }
            }
            .tabViewBottomAccessory {
                if player.current != nil {
                    MiniPlayerBar { showNowPlaying = true }
                }
            }
            .sheet(isPresented: $showNowPlaying) {
                NowPlayingView()
            }
            .onChange(of: model.stationSession) { _, session in
                if session?.requiresUpdate != false { selection = .library }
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
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.title ?? "")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if let error = player.playbackError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                } else {
                    Text(player.current?.artist ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)

            Button {
                player.toggle()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
            }
            .buttonStyle(.plain)

            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill").font(.title3)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}
