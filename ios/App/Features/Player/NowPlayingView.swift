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
        MPVolumeView()
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {}
}

struct NowPlayingView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player

    var body: some View {
        let resolved = CurrentTrackDisplay(item: player.current, collection: model.collectionStore.collection)
        NowPlayingBody(resolved: resolved)
            .artworkAccent(for: resolved.artwork)
    }
}

private struct NowPlayingBody: View {
    let resolved: CurrentTrackDisplay

    @Environment(PlaybackController.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(PreferencesStore.self) private var preferences
    @Environment(\.dismiss) private var dismiss

    @State private var scrubbing: Double?
    @State private var showsQueue = false
    @State private var showsLyrics = false
    @State private var showsConnect = false
    @State private var showsDjWorkspace = false
    @State private var interactions = PageInteractionController()
    private let design = DesignAppearance()

    private var accent: Color {
        design.resolvedAccentInk.swiftUIColor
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
        .pageInteractions(interactions)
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
    }

    private func playerContent(artworkSize: CGFloat) -> some View {
        VStack(spacing: 18) {
            topHeaderBar

            MediaArtwork(path: resolved.artwork, tier: .hero, seed: resolved.title.isEmpty ? player.current?.title : resolved.title)
                .frame(width: artworkSize, height: artworkSize)
                .clipShape(.rect(cornerRadius: DesignTokens.radiusMd))
                .overlay {
                    RoundedRectangle(cornerRadius: DesignTokens.radiusMd)
                        .stroke(design.palette.hairlineSoft.swiftUIColor, lineWidth: 1)
                }
                .shadow(radius: 12, y: 6)

            VStack(spacing: 6) {
                Text(player.current == nil ? StationMessages.shell("nowPlaying.nothingPlaying") : resolved.title)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(player.current == nil ? "" : resolved.artist)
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

            if model.session.capabilities.contains(.lyricsRead), player.lyricsRef != nil {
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
            if player.dj.isActive {
                Button { showsDjWorkspace = true } label: {
                    StatusTag(
                        StationMessages.native("nav.dj"),
                        tone: player.dj.session.transitionPhase == .mixing ? .accent : .info,
                        systemImage: "wand.and.stars"
                    )
                }
                .buttonStyle(.plain)
            }
            if player.loudness.isEnabled, !player.isPodcast, let item = player.current,
               LoudnessPolicy.isMeasured(lufs: item.loudnessLufs, peakDbtp: item.loudnessPeakDbtp) {
                let db = LoudnessPolicy.levelGainDb(lufs: item.loudnessLufs, peakDbtp: item.loudnessPeakDbtp)
                StatusTag(
                    StationMessages.native("playback.loudnessActive", params: ["db": String(format: "%.1f", db)]),
                    tone: .neutral,
                    systemImage: "waveform.path.ecg"
                )
            }
            if let rem = player.sleepTimer.remainingSec {
                StatusTag(
                    StationMessages.native("playback.sleepRemaining", params: ["time": DurationFormatter.formatClock(Double(rem))]),
                    tone: .warning,
                    systemImage: "moon.zzz"
                )
            } else if player.sleepTimer.endOfTrack {
                StatusTag(StationMessages.native("playback.sleepEndOfTrack"), tone: .warning, systemImage: "moon.zzz")
            }
        }
    }

    private var transportControls: some View {
        HStack(spacing: 44) {
            if player.isPodcast {
                Button {
                    model.haptics.impact(.light)
                    player.podcast.skipBack()
                } label: {
                    Image(systemName: skipSymbol(forward: false, seconds: Int(preferences.podcastSkipBackSec)))
                        .font(.title)
                }
                .accessibilityLabel(StationMessages.shell("podcasts.skipBack"))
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
                    player.podcast.skipForward()
                } label: {
                    Image(systemName: skipSymbol(forward: true, seconds: Int(preferences.podcastSkipForwardSec)))
                        .font(.title)
                }
                .accessibilityLabel(StationMessages.shell("podcasts.skipForward"))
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

            if model.session.capabilities.contains(.radio), let seed = player.current, seed.radioRef != nil {
                Button {
                    if player.radio.seed != nil {
                        player.radio.stop()
                    } else {
                        Task {
                            do { try await player.radio.start(from: seed) }
                            catch { interactions.actionFailure = error.localizedDescription }
                        }
                    }
                } label: {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .foregroundStyle(player.radio.seed != nil ? Color.accentColor : .secondary)
                }
                .accessibilityLabel(StationMessages.shell("nowPlaying.radioQueue"))
            }

            if model.session.canUseDj {
                Button { showsDjWorkspace = true } label: {
                    Image(systemName: "wand.and.stars")
                        .foregroundStyle(player.dj.isActive ? Color.accentColor : .secondary)
                }
                .accessibilityLabel(StationMessages.native("nav.dj"))
            }

            if model.session.capabilities.contains(.remote) {
                Button { showsConnect = true } label: {
                    Image(systemName: "hifispeaker.and.homepod")
                        .foregroundStyle(player.remote.control.target == .local ? .secondary : Color.accentColor)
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
            if player.sleepTimer.remainingSec != nil || player.sleepTimer.endOfTrack {
                Button(StationMessages.native("playback.sleepOff"), role: .destructive) {
                    player.sleepTimer.cancel()
                }
            }
            ForEach([15, 30, 45, 60], id: \.self) { mins in
                Button(StationMessages.native("playback.sleepMinutes", params: ["minutes": "\(mins)"])) {
                    player.sleepTimer.start(minutes: mins)
                }
            }
            Button(StationMessages.native("playback.sleepEndOfTrack")) {
                player.sleepTimer.stopAtEndOfTrack()
            }
        } label: {
            Image(systemName: (player.sleepTimer.remainingSec != nil || player.sleepTimer.endOfTrack) ? "moon.zzz.fill" : "moon.zzz")
                .foregroundStyle((player.sleepTimer.remainingSec != nil || player.sleepTimer.endOfTrack) ? Color.accentColor : .secondary)
        }
        .accessibilityLabel(StationMessages.native("playback.sleepTimer"))
    }

    @ViewBuilder
    private var collectionTools: some View {
        if let item = player.current {
            let ref = model.collectionStore.collection?.itemRef(for: item)
            let keys = item.collectionKeys ?? []
            let actions = ref.map {
                model.collectionStore.collectionActions(for: $0, declared: [], keys: keys, favouriteCanSave: true)
            } ?? []
            if let ref, actions.contains(.favourite) || actions.contains(.unfavourite) {
                let marked = actions.contains(.unfavourite)
                Button {
                    model.haptics.impact(.light)
                    Task {
                        await interactions.collectionControls.perform(
                            marked ? .unfavourite : .favourite, CommandRequest(ref: ref), on: model.collectionStore
                        )
                    }
                } label: {
                    Image(systemName: marked ? "heart.fill" : "heart")
                        .foregroundStyle(marked ? accent : Color.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(interactions.collectionControls.busy)
                .accessibilityLabel(StationMessages.main(marked ? "trackActions.removeFav" : "trackActions.addFav"))
                .accessibilityAddTraits(marked ? .isSelected : [])
            }
            let hasCollectionMenu = (model.collectionStore.canEditTrackMetadata && resolved.stationFile != nil)
                || actions.contains(where: { $0 == .save || $0 == .unsave || $0 == .addToPlaylist })
            Menu {
                TrackShareAction(item: item)
                PlayOnDeviceAction(item: item, selection: $interactions.remotePlaybackSelection)
                DjTrackActions(item: item, fromCurrent: true, onError: { interactions.actionFailure = $0 })
                StartRadioAction(item: item, onError: { interactions.actionFailure = $0 })
                if hasCollectionMenu, let ref {
                    CollectionActionButtons(
                        ref: ref, title: item.title, actions: [], controls: interactions.collectionControls,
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
                Text(DurationFormatter.formatClock(scrubbing ?? player.positionSec))
                Spacer()
                Text(player.durationSec.map(DurationFormatter.formatClock) ?? "--:--")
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
