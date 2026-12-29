import Foundation
import SoundsibleContract
import SoundsibleCore

/// Discover, the idle state of Search: the station's recommendation page,
/// the section filter chosen over it, and the feedback sent about its cards.
@MainActor
@Observable
final class DiscoverModel {
    /// Mirrors `VISIT_GAP_MS` on the web: returning sooner keeps the shown feed.
    static let visitGap: TimeInterval = 10 * 60

    let discovery = DiscoveryPageState()
    var selectedSectionID: String?
    /// Changing it asks the page to load again.
    private(set) var refreshTicket = UUID()
    @ObservationIgnored private var pendingRefresh = false
    @ObservationIgnored private var leftAt: Date?

    private let session: StationSessionStore
    private let accountSettings: AccountSettingsStore
    private let client: SoundsibleClient

    init(app: AppModel) {
        self.session = app.session
        self.accountSettings = app.accountSettings
        self.client = app.client
    }

    var supportsDiscovery: Bool { session.capabilities.contains(.discoveryPages) }
    var canWriteLibrary: Bool { session.canWriteLibrary }

    var context: DiscoveryPageState.Context? {
        guard supportsDiscovery, let station = session.pairedConnection else { return nil }
        return .init(surface: .discover, owner: session.cacheOwner(for: station), revision: accountSettings.discoveryRevision)
    }

    /// Bumps when the station pushes a freshly built Discover feed.
    var feedReadyRevision: UUID { accountSettings.discoveryFeedRevision }

    /// The task identity of the load: a new context or a refresh request.
    var loadID: LoadID { LoadID(context: context, refresh: refreshTicket) }

    struct LoadID: Equatable {
        let context: DiscoveryPageState.Context?
        let refresh: UUID
    }

    /// Nothing to show and the station did not answer.
    var failedWithoutPage: Bool {
        discovery.visiblePage == nil && !discovery.loading && discovery.failure != nil
    }

    /// The undo bar belongs to the context on screen.
    var showsFeedbackBar: Bool {
        canWriteLibrary && discovery.context == context
            && (discovery.failedCommand != nil || discovery.pendingUndo != nil)
    }

    func requestRefresh() {
        pendingRefresh = true
        refreshTicket = UUID()
    }

    func noteDisappeared() {
        leftAt = Date()
    }

    func loadFromTask() async {
        let refresh = pendingRefresh
        pendingRefresh = false
        let gapElapsed = leftAt.map { Date().timeIntervalSince($0) >= Self.visitGap } ?? false
        leftAt = nil
        if !refresh, let context, discovery.context == context, !discovery.shouldAcceptFeedReadyPush {
            guard gapElapsed else { return }
        }
        await load(refresh: refresh)
    }

    func handleFeedReady() async {
        guard discovery.shouldAcceptFeedReadyPush else { return }
        await load(refresh: false)
    }

    func load(refresh: Bool) async {
        guard let context, let station = session.pairedConnection else { return }
        await discovery.load(context, client: client, station: station, refresh: refresh) {
            self.context == context
        }
    }

    func sendFeedback(_ verb: CommandVerb, ref: Ref) async {
        guard canWriteLibrary, let context, discovery.context == context,
              let station = session.pairedConnection else { return }
        let command = DiscoveryPageState.Command(verb: verb, ref: ref)
        do {
            try await discovery.send(command, client: client, station: station) {
                self.context?.surface == context.surface
                    && self.context?.owner == context.owner
                    && self.session.phase == .paired(station)
                    && self.session.canWriteLibrary
            }
        } catch {
            if !Task.isCancelled
                && self.context?.surface == context.surface
                && self.context?.owner == context.owner {
                discovery.failedCommand = command
            }
        }
    }
}
