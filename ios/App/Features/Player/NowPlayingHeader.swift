import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// Close, the Normal / DJ switch, and the track's collection actions.
struct NowPlayingHeader: View {
    let model: NowPlayingModel
    let resolved: CurrentTrackDisplay
    let interactions: PageInteractionController

    @Environment(AppModel.self) private var app
    @Environment(PlaybackController.self) private var player
    @Environment(\.dismiss) private var dismiss
    private let design = DesignAppearance()

    var body: some View {
        HStack(spacing: design.density.spaceSm) {
            Button { dismiss() } label: {
                IconView(.chevronDown, size: 24)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(StationMessages.shell("common.close"))

            Spacer(minLength: 0)

            if app.session.canUseDj || player.dj.isActive {
                PlayerModeSwitch(
                    options: [
                        .init(false, StationMessages.shell("nowPlaying.modeLabel").capitalized),
                        .init(true, StationMessages.native("nav.dj")),
                    ],
                    selection: player.dj.isActive,
                    label: StationMessages.shell("nowPlaying.modeSelector")
                ) { enabled in
                    app.haptics.selection()
                    model.setDj(enabled, player: player) { interactions.actionFailure = $0 }
                }
            }

            Spacer(minLength: 0)

            NowPlayingCollectionTools(resolved: resolved, interactions: interactions)
        }
        .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
        .padding(.horizontal, design.density.spaceLg)
        .padding(.top, design.density.spaceMd)
        .padding(.bottom, design.density.space2xs)
    }
}

/// Download, favourite heart, and the track's overflow menu.
private struct NowPlayingCollectionTools: View {
    let resolved: CurrentTrackDisplay
    @Bindable var interactions: PageInteractionController

    @Environment(AppModel.self) private var app
    @Environment(PlaybackController.self) private var player
    @Environment(OfflineStore.self) private var offline
    @State private var confirmRemoveOffline = false
    private let design = DesignAppearance()

    var body: some View {
        HStack(spacing: 0) {
            if let item = player.current {
                let collection = app.collectionStore
                let ref = collection.collection?.itemRef(for: item)
                let keys = item.collectionKeys ?? []
                let actions = ref.map {
                    collection.collectionActions(for: $0, declared: [], keys: keys, favouriteCanSave: true)
                } ?? []

                playerDownloadButton(item: item, ref: ref)

                if let ref, actions.contains(.favourite) || actions.contains(.unfavourite) {
                    let marked = actions.contains(.unfavourite)
                    Button {
                        app.haptics.impact(.light)
                        Task {
                            await interactions.collectionControls.perform(
                                marked ? .unfavourite : .favourite, CommandRequest(ref: ref), on: collection
                            )
                        }
                    } label: {
                        IconView(.heart, size: 22)
                            .foregroundStyle(marked
                                ? design.resolvedAccentInk.swiftUIColor
                                : design.palette.inkPrimary.swiftUIColor)
                            .frame(width: 40, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(interactions.collectionControls.busy)
                    .accessibilityLabel(StationMessages.main(marked ? "trackActions.removeFav" : "trackActions.addFav"))
                    .accessibilityAddTraits(marked ? .isSelected : [])
                }
                let hasCollectionMenu = (collection.canEditTrackMetadata && resolved.stationFile != nil)
                    || actions.contains(where: { $0 == .save || $0 == .unsave || $0 == .addToPlaylist })
                Menu {
                    playerDownloadMenuAction(item: item, ref: ref)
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
                    IconView(.more, size: 22)
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StationMessages.shell("common.more"))
                .confirmationDialog(
                    StationMessages.native("offline.remove"),
                    isPresented: $confirmRemoveOffline,
                    titleVisibility: .visible
                ) {
                    Button(StationMessages.native("offline.remove"), role: .destructive) {
                        offline.unpinTrack(item, stationFileID: resolved.stationFile?.id)
                    }
                    Button(StationMessages.shell("common.cancel"), role: .cancel) {}
                }
                .onChange(of: item.id) { _, _ in
                    confirmRemoveOffline = false
                }
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
    }

    private func stationDownloadRef(for item: PlayableItem, ref: Ref?) -> Ref? {
        guard resolved.stationFile == nil, app.session.capabilities.contains(.downloads) else { return nil }
        let candidate = ref ?? MediaAccess.ref(from: item.streamURL)
        guard let candidate else { return nil }
        switch MediaAccess.refKind(of: candidate) {
        case .catalogTrack:
            return candidate
        case .item:
            // Saved online-only music has an item ref but no station file yet once synced.
            guard app.collectionStore.collection != nil, item.kind != "podcast_episode" else { return nil }
            return candidate
        case .episode:
            let guid = item.listeningEvidence?.podcastEpisodeID
            if let guid, app.collectionStore.collection?.stationPodcastEpisodeGUIDs.contains(guid) == true {
                return nil
            }
            return candidate
        default:
            return nil
        }
    }

    @ViewBuilder
    private func playerDownloadButton(item: PlayableItem, ref: Ref?) -> some View {
        let stationFileID = resolved.stationFile?.id
        if let downloadRef = stationDownloadRef(for: item, ref: ref) {
            if interactions.downloads.isActive(downloadRef) {
                ProgressRing(
                    progress: nil,
                    size: 18,
                    tone: .download,
                    accessibilityLabel: StationMessages.main("downloads.phaseDownloading")
                )
                .frame(width: 40, height: 44)
                .id(item.id)
            } else {
                Button {
                    app.haptics.impact(.light)
                    interactions.requestDownload(downloadRef, title: item.title)
                } label: {
                    IconView(.download, size: 22)
                        .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StationMessages.main("collection.download"))
                .id(item.id)
            }
        } else if let station = app.session.pairedConnection, item.isPlayable,
                  OfflineStore.trackPinID(for: item, stationFileID: stationFileID) != nil {
            switch offline.trackStatus(for: item, stationFileID: stationFileID) {
            case .notDownloaded:
                Button {
                    app.haptics.impact(.light)
                    offline.pinTrack(item, stationFileID: stationFileID, connection: station)
                } label: {
                    IconView(.download, size: 22)
                        .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StationMessages.native("offline.saveCollection"))
                .id(item.id)

            case let .downloading(fraction):
                Button {
                    if offline.canUnpinSingleTrack(item, stationFileID: stationFileID) {
                        app.haptics.impact(.light)
                        offline.unpinTrack(item, stationFileID: stationFileID)
                    }
                } label: {
                    ProgressRing(
                        progress: fraction,
                        size: 18,
                        tone: .download,
                        accessibilityLabel: StationMessages.native("offline.downloading")
                    )
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .id(item.id)

            case let .failed(transferID):
                Button {
                    app.haptics.impact(.light)
                    offline.retry(transferID, connection: station)
                } label: {
                    IconView(.download, size: 22)
                        .foregroundStyle(design.palette.danger.swiftUIColor)
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StationMessages.shell("common.retry"))
                .id(item.id)

            case .downloaded:
                Button {
                    if offline.canUnpinSingleTrack(item, stationFileID: stationFileID) {
                        confirmRemoveOffline = true
                    }
                } label: {
                    IconView(.check, size: 20)
                        .foregroundStyle(design.palette.downloadInk.swiftUIColor)
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!offline.canUnpinSingleTrack(item, stationFileID: stationFileID))
                .accessibilityLabel(StationMessages.native("offline.ready"))
                .id(item.id)
            }
        }
    }

    @ViewBuilder
    private func playerDownloadMenuAction(item: PlayableItem, ref: Ref?) -> some View {
        let stationFileID = resolved.stationFile?.id
        if let downloadRef = stationDownloadRef(for: item, ref: ref) {
            Button {
                interactions.requestDownload(downloadRef, title: item.title)
            } label: {
                Label(
                    StationMessages.main(interactions.downloads.isActive(downloadRef) ? "downloads.phaseDownloading" : "collection.download"),
                    systemImage: "arrow.down.circle"
                )
            }
            .disabled(interactions.downloads.isActive(downloadRef))
        } else if let station = app.session.pairedConnection, item.isPlayable,
                  OfflineStore.trackPinID(for: item, stationFileID: stationFileID) != nil {
            switch offline.trackStatus(for: item, stationFileID: stationFileID) {
            case .notDownloaded:
                Button {
                    offline.pinTrack(item, stationFileID: stationFileID, connection: station)
                } label: {
                    Label(StationMessages.native("offline.saveCollection"), systemImage: "arrow.down.circle")
                }
            case .downloading:
                if offline.canUnpinSingleTrack(item, stationFileID: stationFileID) {
                    Button(role: .destructive) {
                        offline.unpinTrack(item, stationFileID: stationFileID)
                    } label: {
                        Label(StationMessages.native("offline.cancel"), systemImage: "xmark.circle")
                    }
                }
            case let .failed(transferID):
                Button {
                    offline.retry(transferID, connection: station)
                } label: {
                    Label(StationMessages.shell("common.retry"), systemImage: "arrow.clockwise")
                }
                if offline.canUnpinSingleTrack(item, stationFileID: stationFileID) {
                    Button(role: .destructive) {
                        offline.unpinTrack(item, stationFileID: stationFileID)
                    } label: {
                        Label(StationMessages.native("offline.remove"), systemImage: "trash")
                    }
                }
            case .downloaded:
                if offline.canUnpinSingleTrack(item, stationFileID: stationFileID) {
                    Button(role: .destructive) {
                        offline.unpinTrack(item, stationFileID: stationFileID)
                    } label: {
                        Label(StationMessages.native("offline.remove"), systemImage: "trash")
                    }
                }
            }
        }
    }
}

/// The bottom dock: Lyrics and Queue open as panels in the surface; devices
/// and the system route picker sit on the right.
struct NowPlayingDock: View {
    let model: NowPlayingModel

    @Environment(AppModel.self) private var app
    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    var body: some View {
        let hasLyrics = app.session.capabilities.contains(.lyricsRead) && player.lyricsRef != nil
        let count = player.queue.upcoming.count
        HStack(spacing: design.density.spaceSm) {
            if hasLyrics || model.panel == .lyrics {
                pill(
                    icon: .karaokeMic,
                    title: StationMessages.main("nowPlaying.lyricsLabel"),
                    badge: nil,
                    active: model.panel == .lyrics
                ) { model.toggle(.lyrics) }
            }
            pill(
                icon: .queueList,
                title: StationMessages.shell("nowPlaying.queue"),
                badge: count > 0 ? count : nil,
                active: model.panel == .queue
            ) { model.toggle(.queue) }

            Spacer(minLength: 0)

            if app.session.capabilities.contains(.remote) {
                Button { model.activeSheet = .connect } label: {
                    IconView(.device, size: 22)
                        .foregroundStyle(player.remote.control.target == .local
                            ? design.palette.inkSecondary.swiftUIColor
                            : design.resolvedAccentInk.swiftUIColor)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StationMessages.shell("deviceSheet.title"))
            }
            RoutePickerButton()
                .frame(width: 28, height: 28)
                .frame(width: 44, height: 44)
                .accessibilityLabel(StationMessages.native("playback.airplay"))
        }
        .padding(.horizontal, design.density.spaceLg)
        .padding(.vertical, design.density.spaceXs)
    }

    private func pill(
        icon: SoundsibleIcon, title: String, badge: Int?, active: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: design.density.spaceXs) {
                IconView(icon, size: design.density.iconSm)
                Text(title)
                    .font(design.font(.label, weight: .semibold))
                    .lineLimit(1)
                if let badge {
                    Text("\(badge)")
                        .font(design.font(.tiny, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            (active ? design.resolvedInkOnAccent : design.palette.inkPrimary)
                                .withOpacity(0.18).swiftUIColor,
                            in: Capsule()
                        )
                }
            }
            .foregroundStyle(active
                ? design.resolvedInkOnAccent.swiftUIColor
                : design.palette.inkPrimary.swiftUIColor)
            .padding(.horizontal, design.density.spaceMd)
            .frame(minHeight: 36)
            .background(
                active ? design.resolvedAccent.swiftUIColor : design.palette.bgElevated.swiftUIColor,
                in: Capsule()
            )
            .overlay {
                if !active { Capsule().stroke(design.palette.hairline.swiftUIColor, lineWidth: 1) }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
