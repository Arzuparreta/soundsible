import Foundation
import SoundsibleContract
import SoundsibleCore

/// One entity page (album, artist, show, ...): what it loaded, whether more is
/// coming, and what the listener narrowed it to.
@MainActor
@Observable
final class EntityPageModel {
    let ref: Ref
    let fallbackTitle: String

    private(set) var page: Page?
    private(set) var loading = true
    private(set) var nextPageLoading = false
    private(set) var failure: String?
    var episodeQuery = ""
    var stationDownloadsOnly = false
    var expandedSections: Set<String> = []

    private let app: AppModel
    private var requestID = UUID()

    init(ref: Ref, fallbackTitle: String, app: AppModel) {
        self.ref = ref
        self.fallbackTitle = fallbackTitle
        self.app = app
    }

    var title: String { page?.title ?? fallbackTitle }
    var isShow: Bool { page?.kind == .show }
    var isCatalogArtist: Bool { page?.kind == .catalogArtist }

    /// The page as it is drawn: a catalogue artist shows a preview of each
    /// shelf until the listener expands it.
    var displayPage: Page? {
        guard let page else { return nil }
        return isCatalogArtist ? page.preview(railLimit: .max, rowLimit: 5, expandedSectionIDs: expandedSections) : page
    }

    var expandableSections: Set<String> {
        isCatalogArtist ? (page?.expandableSectionIDs(shelfLimit: 4, rowLimit: 5) ?? []) : []
    }

    func isSectionExpanded(_ section: PageSection) -> Bool {
        isCatalogArtist ? expandedSections.contains(section.id) : section.layout != .rail
    }

    func toggleSection(_ section: PageSection) {
        if expandedSections.contains(section.id) {
            expandedSections.remove(section.id)
        } else {
            expandedSections.insert(section.id)
        }
    }

    /// The show's episodes after the search text and the station filter.
    var showFilter: PodcastShowFilter? {
        guard let page, page.kind == .show else { return nil }
        return PodcastShowFilter(
            page: page,
            query: episodeQuery,
            downloadedOnly: stationDownloadsOnly,
            stationEpisodeGUIDs: stationDownloadsOnly ? (app.collectionStore.collection?.stationPodcastEpisodeGUIDs ?? []) : []
        )
    }

    func load(refresh: Bool) async {
        let current = UUID()
        requestID = current
        if page == nil || refresh { loading = true }
        failure = nil
        defer { if requestID == current { loading = false } }
        do {
            let fetched = try await app.client.page(ref: ref, refresh: refresh)
            guard !Task.isCancelled, requestID == current else { return }
            page = fetched
        } catch {
            guard !Task.isCancelled, requestID == current else { return }
            failure = error.localizedDescription
        }
    }

    /// Loads the next page; returns the failure message, if any.
    func loadNextPage() async -> String? {
        guard !nextPageLoading, let initial = page, let pageRef = initial.ref, let cursor = initial.cursor else { return nil }
        nextPageLoading = true
        defer { nextPageLoading = false }
        do {
            let next = try await app.client.page(ref: pageRef, cursor: cursor)
            guard page == initial else { return nil }
            page = initial.appending(next)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func refresh() async {
        await load(refresh: isShow)
        await app.collectionStore.refresh()
    }

    /// The station's downloads filter needs a current collection.
    func stationDownloadsFilterChanged() async {
        if stationDownloadsOnly { await app.collectionStore.refresh() }
    }
}
