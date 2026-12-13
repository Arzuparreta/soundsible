import AVKit
import MediaPlayer
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The system output picker — AirPlay 2 speakers, the car, headphones.
///
/// It is `AVRoutePickerView` and nothing else: routing is the system's to
/// decide, and an app that builds its own list gets one that is wrong the moment
/// a speaker appears.
struct RoutePickerButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .secondaryLabel
        picker.activeTintColor = .tintColor
        return picker
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

private struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let volume = MPVolumeView()
        volume.showsRouteButton = false
        return volume
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {}
}

struct NowPlayingView: View {
    @Environment(PlayerModel.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(OfflineStore.self) private var offline
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(AppearanceStorage.accentSource) private var accentSource = AccentSource.builtInDefault

    @State private var scrubbing: Double?
    @State private var showsQueue = false
    @State private var showsLyrics = false
    @State private var collectionControls = CollectionControls()
    @State private var radioError: String?
    @State private var artworkSeed: (path: String, color: SRGBColor)?
    private let design = DesignAppearance()

    private var artworkPath: String? {
        accentSource.usesArtwork(highContrast: contrast == .increased) ? currentArtwork : nil
    }

    private var accent: Color {
        guard let artworkSeed, artworkSeed.path == artworkPath else { return design.palette.accentInk.swiftUIColor }
        return ArtworkAccent(seed: artworkSeed.color, canvas: design.palette.bgBase, isDark: design.isDark).accentInk.swiftUIColor
    }

    var body: some View {
        GeometryReader { geometry in
            let artworkSize = min(360, max(0, geometry.size.width - 64), max(144, geometry.size.height * 0.43))
            ScrollView {
                playerContent(artworkSize: artworkSize)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: geometry.size.height)
            }
        }
        .presentationDragIndicator(.visible)
        .collectionPresentation(collectionControls)
        .sheet(isPresented: $showsQueue) {
            PlaybackQueueView()
        }
        .sheet(isPresented: $showsLyrics) {
            NowPlayingLyricsView()
        }
        .task(id: artworkPath) { [path = artworkPath] in
            artworkSeed = nil
            guard let path,
                  let seed = await player.artworkSeed(for: path), !Task.isCancelled else { return }
            artworkSeed = (path, seed)
        }
        .alert("Could not start Radio", isPresented: Binding(
            get: { radioError != nil },
            set: { if !$0 { radioError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(radioError ?? "")
        }
    }

    private func playerContent(artworkSize: CGFloat) -> some View {
        VStack(spacing: 20) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Close Now Playing")
                Spacer()
                collectionTools
                if model.capabilities.contains(.lyricsRead), player.lyricsRef != nil {
                    Button { showsLyrics = true } label: {
                        Image(systemName: "quote.bubble")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(StationMessages.main("nowPlaying.lyricsLabel"))
                }
                Button { showsQueue = true } label: {
                    Image(systemName: "list.bullet")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(StationMessages.shell("nowPlaying.queue"))
            }
            .font(.headline)
            .buttonStyle(.plain)
            .padding(.horizontal, 20)

            MediaArtwork(path: currentArtwork)
                .frame(width: artworkSize, height: artworkSize)
                .clipShape(.rect(cornerRadius: DesignTokens.radiusMd))

            VStack(spacing: 6) {
                Text(currentStationFile?.title ?? player.current?.title ?? "Nothing playing")
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(currentStationFile?.artist ?? player.current?.artist ?? "")
                    .foregroundStyle(.secondary)
                if let error = player.playbackError {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 32)

            scrubber

            HStack(spacing: 44) {
                if player.isPodcast {
                    Button { player.skipPodcast(by: -PodcastPolicy.skipSeconds) } label: {
                        Image(systemName: "gobackward.15").font(.title)
                    }
                    .accessibilityLabel(Text("shell.podcasts.skipBack", tableName: "Station"))
                } else {
                    Button { player.previous() } label: {
                        Image(systemName: "backward.fill").font(.title)
                    }
                    .accessibilityLabel("Previous Track")
                }
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(accent)
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                if player.isPodcast {
                    Button { player.skipPodcast(by: PodcastPolicy.skipSeconds) } label: {
                        Image(systemName: "goforward.15").font(.title)
                    }
                    .accessibilityLabel(Text("shell.podcasts.skipForward", tableName: "Station"))
                } else {
                    Button { player.next() } label: {
                        Image(systemName: "forward.fill").font(.title)
                    }
                    .accessibilityLabel("Next Track")
                    .disabled(player.queue.upNext == nil)
                }
            }
            .buttonStyle(.plain)

            HStack(spacing: 32) {
                Button {
                    player.setShuffled(!player.isShuffled)
                } label: {
                    Image(systemName: "shuffle")
                        .foregroundStyle(player.isShuffled ? Color.accentColor : .secondary)
                }
                .accessibilityLabel("Shuffle")
                .accessibilityValue(player.isShuffled ? "On" : "Off")
                Button {
                    player.repeatMode = player.repeatMode.next
                } label: {
                    Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                        .foregroundStyle(player.repeatMode == .off ? .secondary : Color.accentColor)
                }
                // The symbol's own label read "Repeat 1" with repeat off.
                .accessibilityLabel("Repeat")
                .accessibilityValue(player.repeatMode == .off ? "Off" : player.repeatMode == .all ? "All" : "One")
                if model.capabilities.contains(.radio), let seed = player.current, seed.radioRef != nil {
                    Button {
                        if player.radioSeed != nil {
                            player.stopRadio()
                        } else {
                            Task {
                                do { try await player.startRadio(from: seed) }
                                catch { radioError = error.localizedDescription }
                            }
                        }
                    } label: {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .foregroundStyle(player.radioSeed != nil ? Color.accentColor : .secondary)
                    }
                    .accessibilityLabel(player.radioSeed == nil ? "Start Radio" : "Stop Radio")
                }
                RoutePickerButton()
                    .frame(width: 28, height: 28)
                    .accessibilityLabel("Choose where to play")
            }
            .buttonStyle(.plain)
            .font(.title3)

            SystemVolumeSlider()
                .frame(height: 32)
                .padding(.horizontal, 32)

        }
        .padding(.vertical, 16)
    }

    private var currentStationFile: CollectionSong? {
        guard let item = player.current, let collection = model.collection,
              let ref = item.stationFileRef ?? collection.itemRef(for: item) else { return nil }
        return collection.editableMusicFile(ref: ref, trackID: item.trackID)
    }

    private var currentArtwork: MediaPath? {
        if let file = currentStationFile, file.artworkRevision != nil {
            return model.collection?.fileArtwork(file)
        }
        return player.current?.artworkURL
    }

    @ViewBuilder
    private var collectionTools: some View {
        if let item = player.current {
            let ref = model.collection?.itemRef(for: item)
            let keys = item.collectionKeys ?? []
            let actions = ref.map {
                model.collectionActions(for: $0, declared: [], keys: keys, favouriteCanSave: true)
            } ?? []
            let shareURL = offline.trackShareURL(for: item, in: model.collection)
            if let ref, actions.contains(.favourite) || actions.contains(.unfavourite) {
                let marked = actions.contains(.unfavourite)
                Button {
                    Task {
                        await collectionControls.perform(
                            marked ? .unfavourite : .favourite, CommandRequest(ref: ref), on: model
                        )
                    }
                } label: {
                    Image(systemName: marked ? "heart.fill" : "heart")
                        .foregroundStyle(marked ? accent : Color.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(collectionControls.busy)
                .accessibilityLabel(collectionText(marked ? "trackActions.removeFav" : "trackActions.addFav"))
                .accessibilityAddTraits(marked ? .isSelected : [])
            }
            let hasCollectionMenu = (model.canEditTrackMetadata && currentStationFile != nil)
                || actions.contains(where: { $0 == .save || $0 == .unsave || $0 == .addToPlaylist })
            if shareURL != nil || hasCollectionMenu {
                Menu {
                    if let shareURL {
                        TrackShareAction(url: shareURL)
                    }
                    if hasCollectionMenu, let ref {
                        CollectionActionButtons(
                            ref: ref, title: item.title, actions: [], controls: collectionControls,
                            keys: keys, includesFavourite: false, metadataRef: item.stationFileRef, trackID: item.trackID
                        )
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(StationMessages.shell("common.more"))
            }
        }
    }

    private var scrubber: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { scrubbing ?? player.positionSec },
                    set: { scrubbing = $0 }
                ),
                in: 0...max(1, player.durationSec ?? 1),
                onEditingChanged: { editing in
                    if !editing, let target = scrubbing {
                        player.seek(to: target)
                        scrubbing = nil
                    }
                }
            )
            .disabled(player.durationSec == nil)

            HStack {
                Text(clock(scrubbing ?? player.positionSec))
                Spacer()
                Text(player.durationSec.map(clock) ?? "--:--")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 32)
    }

    private func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

extension RepeatMode {
    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}
