import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// One collection screen, projected locally from the account's Sync document.
struct BrowseView: View {
    let itemID: String?
    let title: String

    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(OfflineStore.self) private var offline

    @State private var items: [CarItem] = []
    @State private var isLoading = true
    @State private var failure: String?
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
            } else if let failure = failure ?? model.stationFailure, items.isEmpty {
                ContentUnavailableView(
                    "Could not reach your Soundsible",
                    systemImage: "wifi.exclamationmark",
                    description: Text(failure)
                )
            } else if let failure = failure ?? model.stationFailure {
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
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
            } else if itemID == "podcasts" {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        BrowseView(itemID: "station-podcasts", title: String(localized: "Station downloads"))
                    } label: {
                        Label("Station downloads", systemImage: "arrow.down.circle")
                    }
                }
            } else if offline.isDownloading(itemID) {
                ToolbarItem(placement: .topBarTrailing) {
                    ProgressView()
                        .accessibilityLabel("Downloading")
                }
            } else if !playableItems.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            pinForOffline()
                        } label: {
                            Label("Make available offline", systemImage: "arrow.down.circle")
                        }
                        Button(role: .destructive) {
                            offline.unpin(collectionID: itemID ?? "")
                            if model.useLegacyBrowseCache, itemID?.hasPrefix("playlist:") == true {
                                offline.unpin(collectionID: SyncCollection.legacyPlaylistID(name: title))
                            }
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
            } else if isLoading, items.isEmpty, failure == nil, model.stationFailure == nil {
                ProgressView()
            } else if !isLoading, items.isEmpty, failure == nil, model.stationFailure == nil {
                emptyState
            }
        }
        .refreshable {
            await model.refreshSession()
            await load()
        }
        .task(id: model.stationSession) { await load() }
    }

    /// A node with nothing in it says so, instead of a blank screen that reads
    /// as still loading or broken.
    @ViewBuilder
    private var emptyState: some View {
        if itemID?.hasPrefix("podcast:") == true {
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
                if item.id.hasPrefix("show:") {
                    ContentPageScreen(destination: .entity(item.id, title: item.title))
                } else {
                    BrowseView(itemID: item.id, title: title(for: item))
                }
            } label: {
                MediaRow(title: item.title, subtitle: item.subtitle, duration: item.durationSec)
            }
        } else {
            Button {
                Task {
                    if itemID == "radio" {
                        do { try await player.startRadio(from: item) }
                        catch { failure = error.localizedDescription }
                    } else {
                        do {
                            try await player.playCollection(items, startingAt: index, from: resumePosition(for: item))
                        } catch { failure = error.localizedDescription }
                    }
                }
            } label: {
                ArtworkMediaRow(
                    title: item.title, subtitle: item.subtitle, artwork: item.artworkURL,
                    duration: item.durationSec, isDownloaded: offline.isAvailableOffline(item)
                )
            }
            .buttonStyle(.plain)
            .disabled(!item.isPlayable || (itemID == "radio" && !model.capabilities.contains(.radio)))
        }
    }

    private func title(for item: CarItem) -> String {
        if item.id.hasPrefix("podcast:") {
            return String(localized: "\(item.title) · Station downloads")
        }
        return item.title
    }

    private func load() async {
        guard case let .paired(connection) = model.phase else { return }
        let owner = model.cacheOwner(for: connection)
        let recentCache = model.recentBrowseCache(for: owner)
        failure = nil
        isLoading = true
        defer { isLoading = false }
        // The saved copy goes up at once, so the screen is usable before the
        // engine answers — and when it never does, which is the only way to
        // reach downloaded music without a connection.
        if items.isEmpty {
            if itemID != "recently-played", let cached = await model.collectionCache.cached(owner: owner) {
                guard !Task.isCancelled, model.phase == .paired(connection) else { return }
                if model.useLegacyBrowseCache { offline.migratePins(cached.playlistPinAliases) }
                items = cached.items(for: itemID).items
            } else if let saved = recentCache.load(itemID) ?? (model.useLegacyBrowseCache ? model.browseCache.load(itemID) : nil) {
                guard !Task.isCancelled, model.phase == .paired(connection) else { return }
                items = saved.items
                resumeState = saved.playbackState
            }
        }
        guard case .compatible = model.stationSession, model.phase == .paired(connection) else { return }
        do {
            let collection = try await model.collectionCache.refresh(using: connection, owner: owner)
            let resume = itemID == "recently-played" ? try await model.client.recentPlayback(using: connection) : nil
            let response = collection.items(for: itemID, resume: resume)
            guard !Task.isCancelled, model.phase == .paired(connection) else { return }
            if model.useLegacyBrowseCache { offline.migratePins(collection.playlistPinAliases) }
            items = response.items
            resumeState = response.playbackState
            if itemID == "recently-played" { recentCache.save(response, for: itemID) }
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

    private func pinForOffline() {
        guard let itemID, case let .paired(connection) = model.phase else { return }
        offline.pin(
            collectionID: itemID,
            items: playableItems,
            connection: connection
        )
    }
}
