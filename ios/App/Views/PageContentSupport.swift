import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

enum AppDestination: Hashable, Identifiable {
    case entity(Ref, title: String)
    case playlist(Ref, title: String)
    case librarySection(id: String, title: String)
    case djWorkspace
    case settings

    var id: Self { self }

    @MainActor
    @ViewBuilder
    func destinationView() -> some View {
        switch self {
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
}

@MainActor
@Observable
final class PageInteractionController {
    var collectionControls = CollectionControls()
    var downloads = CatalogDownloadState()
    var remotePlaybackSelection: PlayOnDeviceSelection?
    var pendingCommands: Set<Ref> = []
    var actionFailure: String?

    func requestDownload(_ ref: Ref, title: String, selection: String? = nil, model: AppModel) {
        guard let station = model.pairedConnection else { return }
        let generation = model.pairingGeneration
        downloads.request(
            ref,
            title: title,
            selection: selection,
            client: model.client,
            station: station,
            isCurrent: { model.pairingGeneration == generation && model.phase == .paired(station) },
            onError: { [weak self] message in self?.actionFailure = message }
        )
    }
}

struct PageRenderer: View {
    struct ExpandedShelf: Identifiable, Hashable {
        let id: String
        let title: String
    }

    let page: Page
    @Bindable var interactions: PageInteractionController
    var accentSeed: SRGBColor? = nil
    var headerKind: String? = nil
    var isSectionExpanded: ((PageSection) -> Bool)? = nil
    var expandableSections: Set<String> = []
    var onExpandSection: ((PageSection, String) -> Void)? = nil
    var searchCategory: Binding<MusicSearchCategory>? = nil
    var isDiscover: Bool = false
    var listeningSource: String? = nil
    var onFeedback: ((CommandVerb, Ref) -> Void)? = nil
    var feedbackBusy: Bool = false
    var onAfterCommand: (() async -> Void)? = nil
    var onBeforePlayCard: ((PlayableItem) -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(OfflineStore.self) private var offline
    @Environment(\.locale) private var locale

    var body: some View {
        PageView(
            page: page,
            message: localizedMessage,
            sectionAction: { section in sectionAction(for: section) },
            isSectionExpanded: isSectionExpanded,
            headerKind: headerKind,
            accentSeed: accentSeed,
            moreLabel: StationMessages.shell("common.more"),
            lessLabel: StationMessages.shell("savedEntities.showLess")
        ) { path in
            MediaArtwork(path: path, tier: .hero, seed: page.title)
        } content: { section, index, presentation in
            cardView(section, index: index, presentation: presentation)
        } headerActions: { header in
            if let ref = page.ref {
                headerActionButtons(header, ref: ref)
            }
        }
    }

    private func localizedMessage(_ message: Message) -> String {
        guard page.kind == .podcasts, let country = message.params["country"] else {
            return StationMessages.text(message)
        }
        var localized = message
        localized.params["country"] = locale.localizedString(forRegionCode: country.uppercased()) ?? country.uppercased()
        return StationMessages.text(localized)
    }

    private func sectionAction(for section: PageSection) -> AnyView? {
        if page.kind == .search, let searchCategory {
            return AnyView(MusicSearchSectionAction(section: section, selection: searchCategory))
        }
        guard expandableSections.contains(section.id), let onExpandSection else { return nil }
        let title = section.title.map(StationMessages.text) ?? ""
        let isExpanded = isSectionExpanded?(section) ?? false
        let actionLabel = StationMessages.shell(isExpanded ? "savedEntities.showLess" : "searchHome.seeAll")
        return AnyView(
            Button(actionLabel) {
                onExpandSection(section, title)
            }
            .font(.subheadline)
            .accessibilityLabel("\(actionLabel) \(title)")
        )
    }

    @ViewBuilder
    private func cardView(_ section: PageSection, index: Int, presentation: PageCardPresentation) -> some View {
        let value = section.cards[index]
        if value.actions.contains(.open) {
            if value.ref.hasPrefix("playlist:") {
                let playlistCard = withSyncedPlaylistArtwork(value)
                NavigationLink(value: AppDestination.playlist(value.ref, title: value.title)) {
                    cardLabel(playlistCard, presentation: presentation)
                }
                .buttonStyle(.plain)
                .contextMenu { DuplicatePlaylistButton(ref: value.ref, controls: interactions.collectionControls) }
            } else {
                NavigationLink(value: AppDestination.entity(value.ref, title: value.title)) {
                    cardLabel(value, presentation: presentation)
                }
                .buttonStyle(.plain)
                .contextMenu { cardCommands(value) }
            }
        } else if let item = value.playbackItem(podcastShow: page.show), value.actions.contains(.play) {
            Button {
                model.haptics.selection()
                playCard(item: item, section: section, index: index)
            } label: {
                cardLabel(value, presentation: presentation)
            }
            .buttonStyle(.plain)
            .contextMenu {
                PlaybackRequestActions(item: item, actions: value.actions)
                PlayOnDeviceAction(item: item, selection: $interactions.remotePlaybackSelection)
                DjTrackActions(item: item, onError: { interactions.actionFailure = $0 })
                if value.actions.contains(.startRadio) {
                    StartRadioAction(item: item, onError: { interactions.actionFailure = $0 })
                }
                cardCommands(value)
            }
        } else {
            cardLabel(value, presentation: presentation)
                .contextMenu { cardCommands(value) }
        }
    }

    @ViewBuilder
    private func cardLabel(_ original: Card, presentation: PageCardPresentation) -> some View {
        let card = withSyncedTrackMetadata(original)
        let item = card.playbackItem(podcastShow: page.show)
        let isPlayingThis = item.map(player.isCurrent) ?? false
        switch presentation {
        case let .card(round):
            MediaCard(
                title: card.title,
                subtitle: card.subtitle,
                round: round,
                note: card.note.map(StationMessages.text),
                detail: releaseDetail(card),
                badge: card.badges?.contains(.new) == true ? StationMessages.main("searchHome.badgeNew") : nil,
                isPlaying: isPlayingThis
            ) {
                MediaArtwork(path: card.artwork, tier: .card, seed: card.title)
            }
        case let .row(round):
            ArtworkMediaRow(
                title: card.title,
                subtitle: card.subtitle ?? "",
                annotation: card.note.map(StationMessages.text),
                artwork: card.artwork,
                isRound: round,
                duration: item?.durationSec,
                isDownloaded: item.map(offline.isAvailableOffline) ?? false,
                isPlaying: isPlayingThis
            )
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private func headerActionButtons(_ header: PageHeader, ref: Ref) -> some View {
        let items = page.sections.flatMap(\.cards).compactMap { $0.playbackItem(podcastShow: page.show) }
        CollectionPlaybackButtons(
            items: items,
            title: header.title,
            onError: { interactions.actionFailure = $0 }
        )
        commandButtons(
            header.actions,
            ref: ref,
            title: header.title,
            keys: header.collectionKeys ?? [],
            metadataRef: nil
        )
    }

    @ViewBuilder
    private func cardCommands(_ card: Card) -> some View {
        if let item = card.playbackItem(podcastShow: page.show) {
            TrackShareAction(item: item)
        }
        commandButtons(
            card.actions,
            ref: card.ref,
            title: card.title,
            keys: card.collectionKeys ?? card.playable?.collectionKeys ?? [],
            metadataRef: card.playable?.ref
        )
        if isDiscover, model.canWriteLibrary, let onFeedback {
            if card.actions.contains(.notInterested), let ref = card.feedbackRef {
                Button {
                    onFeedback(.notInterested, ref)
                } label: {
                    Label(StationMessages.main("trackActions.notInterested"), systemImage: "hand.thumbsdown")
                }
                .disabled(feedbackBusy)
            }
            if card.actions.contains(.lessFromArtist), let ref = card.feedbackArtistRef {
                Button {
                    onFeedback(.lessFromArtist, ref)
                } label: {
                    Label(StationMessages.main("trackActions.lessFromArtist"), systemImage: "person.crop.circle.badge.minus")
                }
                .disabled(feedbackBusy)
            }
        }
    }

    @ViewBuilder
    private func commandButtons(
        _ actions: [Action],
        ref: Ref,
        title: String,
        keys: [String],
        metadataRef: Ref?
    ) -> some View {
        CollectionActionButtons(
            ref: ref,
            title: title,
            actions: actions,
            controls: interactions.collectionControls,
            keys: keys,
            metadataRef: metadataRef
        )
        if model.capabilities.contains(.podcasts), model.canWriteLibrary {
            if actions.contains(.subscribe) {
                subscriptionButton(StationMessages.main("podcasts.subscribe"), symbol: "plus", verb: .subscribe, ref: ref)
            } else if actions.contains(.unsubscribe) {
                subscriptionButton(StationMessages.main("podcastShow.unsubscribe"), symbol: "minus", verb: .unsubscribe, ref: ref)
            }
        }
        if model.capabilities.contains(.downloads), actions.contains(.download) {
            Button {
                interactions.requestDownload(ref, title: title, model: model)
            } label: {
                Label(StationMessages.main("downloads.title"), systemImage: "arrow.down.circle")
            }
            .disabled(interactions.downloads.isPending(ref))
        }
    }

    private func subscriptionButton(_ title: String, symbol: String, verb: CommandVerb, ref: Ref) -> some View {
        Button {
            Task {
                guard interactions.pendingCommands.insert(ref).inserted else { return }
                defer { interactions.pendingCommands.remove(ref) }
                do {
                    let result = try await model.changePodcastSubscription(verb, ref: ref)
                    if result.status == .done || result.status == .unchanged {
                        await onAfterCommand?()
                    }
                } catch is CancellationError {
                    return
                } catch {
                    interactions.actionFailure = error.localizedDescription
                }
            }
        } label: {
            Label(title, systemImage: symbol)
        }
        .disabled(interactions.pendingCommands.contains(ref))
    }

    private func playCard(item: PlayableItem, section: PageSection, index: Int) {
        onBeforePlayCard?(item)
        let source = listeningSource ?? (page.kind == .discover ? "discover" : nil)
        Task {
            do {
                if page.sectionPlaysAsContext(section.id) {
                    try await player.play(cards: section.cards, startingAt: index, title: page.title, podcastShow: page.show)
                } else {
                    try await player.playCollection([item], startingAt: 0, listeningSource: source)
                }
            } catch {
                interactions.actionFailure = error.localizedDescription
            }
        }
    }

    private func withSyncedPlaylistArtwork(_ card: Card) -> Card {
        guard let collection = model.collection, let playlist = collection.playlist(ref: card.ref) else { return card }
        var copy = card
        copy.artwork = collection.playlistArtwork(playlist)
        return copy
    }

    private func withSyncedTrackMetadata(_ card: Card) -> Card {
        guard let collection = model.collection,
              let file = collection.editableMusicFile(ref: card.playable?.ref ?? card.ref),
              file.metadataModifiedByUser == true else { return card }
        var copy = card
        copy.title = file.title
        copy.subtitle = file.artist
        if file.artworkRevision != nil {
            copy.artwork = collection.fileArtwork(file)
        }
        return copy
    }

    private func releaseDetail(_ card: Card) -> String? {
        guard let value = card.date, value.count == 10,
              let date = CardDateFormatter.parse(value) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var style = Date.FormatStyle(calendar: calendar, timeZone: .gmt).month(.abbreviated).day()
        if !calendar.isDate(date, equalTo: .now, toGranularity: .year) { style = style.year() }
        let recordType: String? = switch card.catalog?.recordType {
        case "single": StationMessages.shell("searchHome.recordTypeSingle")
        case "ep": StationMessages.shell("searchHome.recordTypeEp")
        default: nil
        }
        return [recordType, date.formatted(style)].compactMap { $0 }.joined(separator: " · ")
    }
}

struct PageInteractionModifier: ViewModifier {
    @Bindable var interactions: PageInteractionController
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .collectionPresentation(interactions.collectionControls)
            .playOnDevicePicker($interactions.remotePlaybackSelection)
            .modifier(
                CatalogDownloadPresentation(
                    review: $interactions.downloads.review,
                    select: { review, candidate in
                        interactions.downloads.review = nil
                        interactions.requestDownload(review.ref, title: review.title, selection: candidate.selection, model: model)
                    },
                    disappear: {}
                )
            )
            .errorAlert(message: $interactions.actionFailure)
    }
}

extension View {
    func pageInteractions(_ interactions: PageInteractionController) -> some View {
        modifier(PageInteractionModifier(interactions: interactions))
    }

    func withAppNavigationDestinations() -> some View {
        navigationDestination(for: AppDestination.self) { destination in
            destination.destinationView()
        }
    }
}

struct StationUpdateBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.stationSession?.requiresUpdate == true {
            let text: String = switch model.stationSession {
            case .updateApp:
                String(localized: "Update Soundsible to connect to this station.")
            default:
                String(localized: "Update your Soundsible station server to connect.")
            }
            NoticeBanner(tone: .warning, message: text)
        }
    }
}
