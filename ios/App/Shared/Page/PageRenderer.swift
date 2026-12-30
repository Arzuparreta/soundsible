import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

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
    @Environment(PlaybackController.self) private var player
    @Environment(OfflineStore.self) private var offline
    @Environment(\.locale) private var locale
    private let design = DesignAppearance()

    private var prefetchKey: [String] {
        page.sections.prefix(4).flatMap { $0.cards.prefix(6).compactMap(\.artwork) }
    }

    var body: some View {
        let _ = interactions.attach(model)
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
        .task(id: prefetchKey) {
            model.artworkService?.prefetch(page: page)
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
            .font(design.font(.label, weight: .semibold))
            .foregroundStyle(design.resolvedAccentInk.swiftUIColor)
            .accessibilityLabel("\(actionLabel) \(title)")
        )
    }

    @ViewBuilder
    private func cardView(_ section: PageSection, index: Int, presentation: PageCardPresentation) -> some View {
        let value = section.cards[index]
        if value.actions.contains(.open) {
            if value.ref.hasPrefix("playlist:") {
                let playlistCard = withSyncedPlaylistArtwork(value)
                NavigationLink(value: Route.playlist(value.ref, title: value.title)) {
                    cardLabel(playlistCard, presentation: presentation)
                }
                .buttonStyle(.plain)
                .contextMenu { DuplicatePlaylistButton(ref: value.ref, controls: interactions.collectionControls) }
            } else {
                NavigationLink(value: Route.page(value.ref, title: value.title)) {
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
                TrackOfflineMenuAction(item: item, onError: { interactions.actionFailure = $0 })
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
        if isDiscover, interactions.canSendFeedback, let onFeedback {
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
        if let verb = interactions.subscriptionVerb(actions) {
            if verb == .subscribe {
                subscriptionButton(StationMessages.main("podcasts.subscribe"), icon: .plus, verb: verb, ref: ref)
            } else {
                subscriptionButton(StationMessages.main("podcastShow.unsubscribe"), icon: .remove, verb: verb, ref: ref)
            }
        }
        if interactions.offersDownload(actions) {
            Button {
                interactions.requestDownload(ref, title: title)
            } label: {
                Label { Text(StationMessages.main("downloads.title")) } icon: { IconView(.download) }
            }
            .disabled(interactions.downloads.isPending(ref))
        }
    }

    private func subscriptionButton(_ title: String, icon: SoundsibleIcon, verb: CommandVerb, ref: Ref) -> some View {
        Button {
            Task { await interactions.changeSubscription(verb, ref: ref, afterChange: onAfterCommand) }
        } label: {
            Label { Text(title) } icon: { IconView(icon) }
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
        guard let collection = model.collectionStore.collection, let playlist = collection.playlist(ref: card.ref) else { return card }
        var copy = card
        copy.artwork = collection.playlistArtwork(playlist)
        return copy
    }

    private func withSyncedTrackMetadata(_ card: Card) -> Card {
        guard let collection = model.collectionStore.collection,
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
