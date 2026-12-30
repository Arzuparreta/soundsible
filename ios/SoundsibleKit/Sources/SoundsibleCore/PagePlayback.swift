import SoundsibleContract

public extension PlayableItem {
    var radioRef: Ref? {
        guard kind != "podcast_episode" else { return nil }
        if id.hasPrefix("catalog_track:") { return id }
        if let streamURL, streamURL.hasPrefix(MediaAccess.prefix + "item:") {
            return String(streamURL.dropFirst(MediaAccess.prefix.count))
        }
        if let itemID { return "item:\(itemID)" }
        if let trackID, kind == "track" { return "item:\(trackID)" }
        return nil
    }
}

public extension Card {
    /// Convert a Page card to the native player's input, preserving collection identity.
    var playbackItem: PlayableItem? { playbackItem(podcastShow: nil) }

    func playbackItem(podcastShow: ShowDetails?) -> PlayableItem? {
        guard let playable else { return nil }
        let isPodcast = episode != nil || playable.ref.hasPrefix("episode:")
        // Early Pages used a bare collection ID for addressable items.
        let legacyItemID = playable.ref.hasPrefix("item:") && !playable.ref.hasPrefix("item:~")
            ? String(playable.ref.dropFirst("item:".count)) : nil
        let duration = playable.duration.flatMap { Int(exactly: $0.rounded(.towardZero)) }
        // Pages and listening plans emit a singleton yt key when the
        // catalog playable names a video. Described recordings carry other
        // evidence and are resolved by the station when played.
        let keys = playable.collectionKeys ?? []
        let video = playable.ref.hasPrefix("catalog_track:") && keys.count == 1 && keys[0].hasPrefix("yt:")
            ? String(keys[0].dropFirst(3)) : nil
        let evidenceVideo = video
            ?? recordingKey("yt:", in: keys)
            ?? catalog?.externalIds?["youtube_id"]?.stringValue
        return PlayableItem(
            id: playable.ref,
            kind: isPodcast ? "podcast_episode" : "playable",
            trackID: catalog?.trackId,
            itemID: playable.itemId ?? catalog?.itemId ?? legacyItemID,
            title: title,
            subtitle: subtitle ?? "",
            artist: catalog?.artist ?? subtitle ?? "",
            album: catalog?.album ?? "",
            durationSec: duration,
            artworkURL: artwork,
            streamURL: playable.media,
            collectionKeys: playable.collectionKeys,
            podcastProgressKeys: episode.map {
                PodcastProgressStore.episodeKeys(
                    enclosure: $0.enclosure, feed: podcastShow?.feed,
                    subscription: podcastShow?.subscriptionId, guid: $0.guid
                )
            },
            listeningEvidence: ListeningEvidence(
                youtubeID: evidenceVideo,
                deezerID: recordingKey("deezer:", in: keys),
                deezerArtistID: catalog?.externalIds?["deezer_artist_id"]?.stringValue,
                isrc: recordingKey("isrc:", in: keys),
                mbid: recordingKey("mb:", in: keys),
                podcastFeedID: podcastShow?.subscriptionId ?? podcastShow?.feed,
                podcastEpisodeID: episode?.guid
            ),
            trackShareCapsule: TrackSharePolicy.capsule(
                video: video, podcast: isPodcast, rawTitle: title, rawArtist: catalog?.artist ?? subtitle,
                rawAlbum: catalog?.album, duration: playable.duration
            ),
            isPlayable: true
        )
    }

    private func recordingKey(_ prefix: String, in keys: [String]) -> String? {
        let matches = keys.filter { $0.hasPrefix(prefix) }
        guard matches.count == 1, let match = matches.first else { return nil }
        return String(match.dropFirst(prefix.count))
    }
}

public extension ListeningPlanItem {
    var playbackItem: PlayableItem? {
        guard let playable else { return nil }
        let card = Card(
            ref: playable.ref, title: title, subtitle: artist,
            artwork: "\(MediaAccess.prefix)\(playable.ref)/artwork",
            playable: playable, actions: [.play], catalog: CatalogCardDetails(artist: artist, album: album, trackId: trackId)
        )
        return card.playbackItem
    }
}

public extension Page {
    func sectionPlaysAsContext(_ sectionID: String) -> Bool {
        switch (kind, sectionID) {
        case (.catalogAlbum, "tracks"), (.album, "tracks"),
             (.artist, "tracks"), (.artist, "top_tracks"),
             (.catalogArtist, "tracks"), (.catalogArtist, "top_tracks"),
             (.show, "episodes"), (.podcastChartEpisode, "episodes"):
            return true
        default:
            return false
        }
    }

    func appending(_ next: Page) -> Page {
        guard ref == next.ref, kind == next.kind else { return self }
        var merged = self
        merged.cursor = next.cursor == cursor ? nil : next.cursor
        merged.partial = partial || next.partial
        for section in next.sections {
            if let index = merged.sections.firstIndex(where: { $0.id == section.id }) {
                let seen = Set(merged.sections[index].cards.map(\.ref))
                merged.sections[index].cards += section.cards.filter { !seen.contains($0.ref) }
            } else {
                merged.sections.append(section)
            }
        }
        return merged
    }

    /// Slices shelf cards for overview surfaces while keeping hero and explicitly expanded sections intact.
    func preview(railLimit: Int = 10, rowLimit: Int = 5, expandedSectionIDs: Set<String> = []) -> Page {
        var copy = self
        for idx in copy.sections.indices {
            if expandedSectionIDs.contains(copy.sections[idx].id) { continue }
            switch copy.sections[idx].layout {
            case .rail, .grid, .gridRound:
                if railLimit < copy.sections[idx].cards.count {
                    copy.sections[idx].cards = Array(copy.sections[idx].cards.prefix(max(0, railLimit)))
                }
            case .rows, .unknown:
                if rowLimit < copy.sections[idx].cards.count {
                    copy.sections[idx].cards = Array(copy.sections[idx].cards.prefix(max(0, rowLimit)))
                }
            case .hero:
                break
            }
        }
        return copy
    }

    /// Identifiers of sections that hold more items than the overview preview threshold.
    func expandableSectionIDs(limit: Int = 5) -> Set<String> {
        expandableSectionIDs(shelfLimit: limit, rowLimit: limit)
    }

    /// Identifiers of collapsible sections that exceed their layout-specific thresholds, excluding heroes.
    func expandableSectionIDs(shelfLimit: Int, rowLimit: Int) -> Set<String> {
        Set(
            sections.filter { section in
                switch section.layout {
                case .rail, .grid, .gridRound:
                    return section.cards.count > shelfLimit
                case .rows, .unknown:
                    return section.cards.count > rowLimit
                case .hero:
                    return false
                }
            }.map(\.id)
        )
    }

    /// Returns a copy filtered to a single section when `sectionID` is provided.
    func filtering(sectionID: String?) -> Page {
        guard let sectionID else { return self }
        var copy = self
        copy.sections = sections.filter { $0.id == sectionID }
        return copy
    }

    /// Projects a single section for its expanded view, widening `.rail` to `.grid` while preserving `.gridRound`.
    func expanded(sectionID: String) -> Page? {
        guard var section = sections.first(where: { $0.id == sectionID }),
              !section.cards.isEmpty else {
            return nil
        }
        section.title = nil
        if section.layout == .rail {
            section.layout = .grid
        }
        var copy = self
        copy.sections = [section]
        return copy
    }
}

/// Filtering keeps the rendered card order and preserves the page cursor and header.
public struct PodcastShowFilter {
    public enum EmptyState {
        case noEpisodes, noDownloads, noMatches
    }

    public let page: Page
    public let emptyState: EmptyState?

    public init(page: Page, query: String, downloadedOnly: Bool, stationEpisodeGUIDs: Set<String>) {
        let query = CollectionSearchPolicy.normalize(query)
        var filtered = page
        var hasCandidates = false
        var hasMatches = false
        for index in filtered.sections.indices where filtered.sections[index].id == "episodes" {
            let cards = page.sections[index].cards
            let candidates = downloadedOnly ? cards.filter { card in
                card.episode?.guid.map { stationEpisodeGUIDs.contains($0) } ?? false
            } : cards
            let matches = candidates.filter { CollectionSearchPolicy.matches(query, fields: [$0.title]) }
            hasCandidates = hasCandidates || !candidates.isEmpty
            hasMatches = hasMatches || !matches.isEmpty
            filtered.sections[index].cards = matches
        }
        self.page = filtered
        if hasMatches {
            emptyState = nil
        } else if hasCandidates {
            emptyState = .noMatches
        } else {
            emptyState = downloadedOnly ? .noDownloads : .noEpisodes
        }
    }
}
