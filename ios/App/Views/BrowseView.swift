import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// One screen for every node of the car tree.
///
/// The engine returns the same shape for the root, a playlist and a podcast, so
/// one view renders all of them and navigation is just another item id.
struct BrowseView: View {
    let itemID: String?
    let title: String

    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(OfflineStore.self) private var offline

    @State private var items: [CarItem] = []
    @State private var isLoading = true
    @State private var failure: String?
    @State private var isPinning = false
    /// Where the last session stopped; only `recently-played` carries it.
    @State private var resumeState: RemotePlaybackState?

    var body: some View {
        List {
            if model.stationSession?.requiresUpdate == true {
                Label {
                    switch model.stationSession {
                    case .updateApp:
                        Text("Update the Soundsible app to connect to this station.")
                    default:
                        Text("Update Soundsible on the server to connect from this app.")
                    }
                } icon: {
                    Image(systemName: "arrow.trianglehead.clockwise")
                }
            } else if let failure, items.isEmpty {
                ContentUnavailableView(
                    "Could not reach your Soundsible",
                    systemImage: "wifi.exclamationmark",
                    description: Text(failure)
                )
            } else if let failure {
                // The saved copy is on screen; say it is one, and why.
                Label {
                    Text("Showing the last saved copy. \(failure)")
                } icon: {
                    Image(systemName: "wifi.exclamationmark")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                row(for: item, at: index)
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(itemID == nil ? .large : .inline)
        .toolbar {
            if itemID == nil {
                if model.stationSession?.capabilities(implemented: [.search]).contains(.search) == true {
                    ToolbarItem(placement: .topBarLeading) {
                        NavigationLink(value: ContentPageScreen.Destination.search) {
                            Label("Search", systemImage: "magnifyingglass")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
            } else if isPinning {
                // Downloads run one track at a time and can take minutes; the
                // menu came back at once and nothing said they had started.
                ToolbarItem(placement: .topBarTrailing) {
                    ProgressView()
                        .accessibilityLabel("Downloading")
                }
            } else if !playableItems.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            Task { await pinForOffline() }
                        } label: {
                            Label("Make available offline", systemImage: "arrow.down.circle")
                        }
                        Button(role: .destructive) {
                            offline.unpin(collectionID: itemID ?? "")
                        } label: {
                            Label("Remove downloads", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .overlay {
            if model.stationSession?.requiresUpdate == true {
                EmptyView()
            } else if isLoading, items.isEmpty, failure == nil {
                ProgressView()
            } else if !isLoading, items.isEmpty, failure == nil {
                emptyState
            }
        }
        .refreshable {
            await model.refreshSession()
            await load()
        }
        .task(id: model.stationSession) { await load() }
        .reservesMiniPlayerSpace()
    }

    /// A node with nothing in it says so, instead of a blank screen that reads
    /// as still loading or broken.
    @ViewBuilder
    private var emptyState: some View {
        if itemID?.hasPrefix("podcast:") == true {
            // The engine's car tree offers only episodes this account has
            // downloaded; a followed show with none lists nothing.
            ContentUnavailableView(
                "No downloaded episodes",
                systemImage: "mic",
                description: Text("Episodes you download in Soundsible appear here.")
            )
        } else {
            ContentUnavailableView("Nothing here yet", systemImage: "music.note.list")
        }
    }

    private var playableItems: [CarItem] {
        items.filter(\.isPlayable)
    }

    @ViewBuilder
    private func row(for item: CarItem, at index: Int) -> some View {
        if item.isBrowsable {
            NavigationLink {
                BrowseView(itemID: item.id, title: item.title)
            } label: {
                MediaRow(title: item.title, subtitle: item.subtitle, duration: item.durationSec)
            }
        } else {
            Button {
                player.play(items: items, startingAt: index, from: resumePosition(for: item))
            } label: {
                MediaRow(
                    title: item.title,
                    subtitle: item.subtitle,
                    duration: item.durationSec,
                    isDownloaded: offline.isAvailableOffline(item)
                )
            }
            .buttonStyle(.plain)
            .disabled(!item.isPlayable)
        }
    }

    private func load() async {
        failure = nil
        isLoading = true
        defer { isLoading = false }
        // The saved copy goes up at once, so the screen is usable before the
        // engine answers — and when it never does, which is the only way to
        // reach downloaded music without a connection.
        if items.isEmpty, let saved = model.browseCache.load(itemID) {
            items = saved.items
            resumeState = saved.playbackState
        }
        guard model.stationSession?.requiresUpdate != true else { return }
        do {
            // `Optional.map` cannot carry an `await`, so the branch is explicit.
            let response: CarItemsResponse
            if let itemID {
                response = try await model.client.items(itemID)
            } else {
                response = try await model.client.home()
            }
            guard !Task.isCancelled else { return }
            items = response.items
            resumeState = response.playbackState
            model.browseCache.save(response, for: itemID)
        } catch {
            guard !Task.isCancelled else { return }
            failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Log.network.error("Browsing \(itemID ?? "home", privacy: .public) failed: \(failure ?? "", privacy: .public)")
        }
    }

    /// "Resume the latest Soundsible session" means from where it stopped,
    /// not from the top of the track.
    private func resumePosition(for item: CarItem) -> Double {
        guard let state = resumeState,
              let trackID = state.trackID,
              trackID == item.trackID || trackID == item.id,
              let position = state.positionSec, position > 0
        else { return 0 }
        return position
    }

    private func pinForOffline() async {
        guard let itemID, case let .paired(connection) = model.phase else { return }
        isPinning = true
        defer { isPinning = false }
        await offline.pin(
            collectionID: itemID,
            items: playableItems,
            connection: connection
        )
    }
}
