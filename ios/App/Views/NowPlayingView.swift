import AVKit
import MediaPlayer
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// System AirPlay / Bluetooth / headphone route picker.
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
    @Environment(PreferencesStore.self) private var preferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var remotePlaybackSelection: PlayOnDeviceSelection?
    @State private var scrubbing: Double?
    @State private var showsQueue = false
    @State private var showsLyrics = false
    @State private var showsConnect = false
    @State private var showsDjWorkspace = false
    @State private var collectionControls = CollectionControls()
    @State private var radioError: String?
    @State private var artworkSeed: (path: String, color: SRGBColor)?
    private let design = DesignAppearance()

    private var artworkPath: String? {
        preferences.accentSource.usesArtwork(highContrast: contrast == .increased) ? currentArtwork : nil
    }

    private var accent: Color {
        guard let artworkSeed, artworkSeed.path == artworkPath else {
            return design.palette.accentInk.swiftUIColor
        }
        return ArtworkAccent(seed: artworkSeed.color, canvas: design.palette.bgBase, isDark: design.isDark).accentInk.swiftUIColor
    }

    var body: some View {
        GeometryReader { geometry in
            let artworkSize = min(360, max(0, geometry.size.width - 64), max(144, geometry.size.height * 0.42))
            ScrollView {
                playerContent(artworkSize: artworkSize)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: geometry.size.height)
            }
        }
        .presentationDragIndicator(.visible)
        .collectionPresentation(collectionControls)
        .playOnDevicePicker($remotePlaybackSelection)
        .sheet(isPresented: $showsQueue) {
            PlaybackQueueView()
        }
        .sheet(isPresented: $showsLyrics) {
            NowPlayingLyricsView()
        }
        .sheet(isPresented: $showsConnect) {
            ConnectSheet()
        }
        .sheet(isPresented: $showsDjWorkspace) {
            NavigationStack {
                DjWorkspaceView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(StationMessages.native("common.done")) { showsDjWorkspace = false }
                        }
                    }
            }
        }
        .task(id: artworkPath) { [path = artworkPath] in
            artworkSeed = nil
            guard let path,
                  let seed = await player.artworkSeed(for: path), !Task.isCancelled else { return }
            artworkSeed = (path, seed)
        }
        .alert(StationMessages.shell("common.loadFailed"), isPresented: Binding(
            get: { radioError != nil },
            set: { if !$0 { radioError = nil } }
        )) {
            Button(StationMessages.native("common.ok"), role: .cancel) {}
        } message: {
            Text(radioError ?? "")
        }
    }

    private func playerContent(artworkSize: CGFloat) -> some View {
        VStack(spacing: 18) {
            topHeaderBar

            MediaArtwork(path: currentArtwork, tier: .hero, seed: player.current?.title)
                .frame(width: artworkSize, height: artworkSize)
                .clipShape(.rect(cornerRadius: DesignTokens.radiusMd))
                .shadow(radius: 12, y: 6)

            VStack(spacing: 6) {
                Text(currentStationFile?.title ?? player.current?.title ?? StationMessages.shell("nowPlaying.nothingPlaying"))
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(currentStationFile?.artist ?? player.current?.artist ?? "")
                    .foregroundStyle(.secondary)

                statusBadgesRow

                if let error = player.playbackError {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 32)

            scrubber

            transportControls

            secondaryControls

            SystemVolumeSlider()
                .frame(height: 32)
                .padding(.horizontal, 32)
        }
        .padding(.vertical, 16)
    }

    private var topHeaderBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(StationMessages.shell("common.close"))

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
    }

    @ViewBuilder
    private var statusBadgesRow: some View {
        HStack(spacing: 8) {
            if player.djActive {
                Button { showsDjWorkspace = true } label: {
                    StatusTag(
                        StationMessages.native("nav.dj"),
                        tone: player.djSession.transitionPhase == .mixing ? .accent : .info,
                        systemImage: "wand.and.stars"
                    )
                }
                .buttonStyle(.plain)
            }
            if player.volumeLevelingEnabled, !player.isPodcast, let item = player.current,
               LoudnessPolicy.isMeasured(lufs: item.loudnessLufs, peakDbtp: item.loudnessPeakDbtp) {
                let db = LoudnessPolicy.levelGainDb(lufs: item.loudnessLufs, peakDbtp: item.loudnessPeakDbtp)
                StatusTag(
                    StationMessages.native("playback.loudnessActive", params: ["db": String(format: "%.1f", db)]),
                    tone: .neutral,
                    systemImage: "waveform.path.ecg"
                )
            }
            if let rem = player.sleepTimerRemainingSec {
                StatusTag(
                    StationMessages.native("playback.sleepRemaining", params: ["time": clock(Double(rem))]),
                    tone: .warning,
                    systemImage: "moon.zzz"
                )
            } else if player.sleepTimerEndOfTrack {
                StatusTag(StationMessages.native("playback.sleepEndOfTrack"), tone: .warning, systemImage: "moon.zzz")
            }
        }
    }

    private var transportControls: some View {
        HStack(spacing: 44) {
            if player.isPodcast {
                Button {
                    model.haptics.impact(.light)
                    player.skipPodcastBack()
                } label: {
                    Image(systemName: skipSymbol(forward: false, seconds: Int(preferences.podcastSkipBackSec)))
                        .font(.title)
                }
                .accessibilityLabel(Text("shell.podcasts.skipBack", tableName: "Station"))
            } else {
                Button {
                    model.haptics.impact(.light)
                    player.previous()
                } label: {
                    Image(systemName: "backward.fill").font(.title)
                }
                .accessibilityLabel(StationMessages.shell("common.prev"))
            }

            Button {
                model.haptics.impact(.medium)
                player.toggle()
            } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(accent)
            }
            .accessibilityLabel(player.isPlaying ? StationMessages.shell("common.pause") : StationMessages.shell("common.play"))

            if player.isPodcast {
                Button {
                    model.haptics.impact(.light)
                    player.skipPodcastForward()
                } label: {
                    Image(systemName: skipSymbol(forward: true, seconds: Int(preferences.podcastSkipForwardSec)))
                        .font(.title)
                }
                .accessibilityLabel(Text("shell.podcasts.skipForward", tableName: "Station"))
            } else {
                Button {
                    model.haptics.impact(.light)
                    player.next()
                } label: {
                    Image(systemName: "forward.fill").font(.title)
                }
                .accessibilityLabel(StationMessages.shell("common.next"))
                .disabled(player.queue.upNext == nil)
            }
        }
        .buttonStyle(.plain)
    }

    private var secondaryControls: some View {
        HStack(spacing: 24) {
            Button {
                model.haptics.selection()
                player.setShuffled(!player.isShuffled)
            } label: {
                Image(systemName: "shuffle")
                    .foregroundStyle(player.isShuffled ? Color.accentColor : .secondary)
            }
            .accessibilityLabel(StationMessages.shell("nowPlaying.shuffle"))

            Button {
                model.haptics.selection()
                player.repeatMode = player.repeatMode.next
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(player.repeatMode == .off ? .secondary : Color.accentColor)
            }
            .accessibilityLabel(StationMessages.shell("nowPlaying.repeat"))

            speedMenu

            sleepTimerMenu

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
                .accessibilityLabel(StationMessages.shell("nowPlaying.radioQueue"))
            }

            if model.canUseDj {
                Button { showsDjWorkspace = true } label: {
                    Image(systemName: "wand.and.stars")
                        .foregroundStyle(player.djActive ? Color.accentColor : .secondary)
                }
                .accessibilityLabel(StationMessages.native("nav.dj"))
            }

            if model.capabilities.contains(.remote) {
                Button { showsConnect = true } label: {
                    Image(systemName: "hifispeaker.and.homepod")
                        .foregroundStyle(player.remoteControl.target == .local ? .secondary : Color.accentColor)
                }
                .accessibilityLabel(StationMessages.shell("deviceSheet.title"))
            }

            RoutePickerButton()
                .frame(width: 28, height: 28)
                .accessibilityLabel(StationMessages.native("playback.airplay"))
        }
        .buttonStyle(.plain)
        .font(.title3)
    }

    private var speedMenu: some View {
        let presets: [Double] = player.isPodcast
            ? [0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]
            : [0.75, 1.0, 1.25, 1.5, 2.0]
        return Menu {
            ForEach(presets, id: \.self) { rate in
                Button {
                    player.setPlaybackSpeed(rate)
                } label: {
                    if abs(player.effectivePlaybackSpeed - rate) < 0.01 {
                        Label("\(rate, specifier: "%.2g")x", systemImage: "checkmark")
                    } else {
                        Text("\(rate, specifier: "%.2g")x")
                    }
                }
            }
        } label: {
            Text("\(player.effectivePlaybackSpeed, specifier: "%.2g")x")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(abs(player.effectivePlaybackSpeed - 1.0) > 0.01 ? Color.accentColor : .secondary)
        }
        .accessibilityLabel(StationMessages.native("playback.speed"))
    }

    private var sleepTimerMenu: some View {
        Menu {
            if player.sleepTimerRemainingSec != nil || player.sleepTimerEndOfTrack {
                Button(StationMessages.native("playback.sleepOff"), role: .destructive) {
                    player.cancelSleepTimer()
                }
            }
            ForEach([15, 30, 45, 60], id: \.self) { mins in
                Button(StationMessages.native("playback.sleepMinutes", params: ["minutes": "\(mins)"])) {
                    player.startSleepTimer(minutes: mins)
                }
            }
            Button(StationMessages.native("playback.sleepEndOfTrack")) {
                player.setSleepTimerEndOfTrack()
            }
        } label: {
            Image(systemName: (player.sleepTimerRemainingSec != nil || player.sleepTimerEndOfTrack) ? "moon.zzz.fill" : "moon.zzz")
                .foregroundStyle((player.sleepTimerRemainingSec != nil || player.sleepTimerEndOfTrack) ? Color.accentColor : .secondary)
        }
        .accessibilityLabel(StationMessages.native("playback.sleepTimer"))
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
            if let ref, actions.contains(.favourite) || actions.contains(.unfavourite) {
                let marked = actions.contains(.unfavourite)
                Button {
                    model.haptics.impact(.light)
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
            Menu {
                TrackShareAction(item: item)
                PlayOnDeviceAction(item: item, selection: $remotePlaybackSelection)
                if model.canUseDj, !player.isPodcast {
                    Button {
                        Task { try? await player.startDjFromCurrent() }
                    } label: {
                        Label(StationMessages.main("musicExplorer.startDjFromCurrent"), systemImage: "wand.and.stars")
                    }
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

    private func skipSymbol(forward: Bool, seconds: Int) -> String {
        let prefix = forward ? "goforward" : "gobackward"
        switch seconds {
        case 5, 10, 15, 30, 45, 60, 75, 90:
            return "\(prefix).\(seconds)"
        default:
            return prefix
        }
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
