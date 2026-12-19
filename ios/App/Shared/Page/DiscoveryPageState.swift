import Foundation
import Observation
import SoundsibleContract
import SoundsibleCore

/// One native visit to Discover or Home's independent releases shelf.
@MainActor
@Observable
final class DiscoveryPageState {
    enum Surface: Hashable {
        case discover, newReleases
    }

    struct Context: Equatable {
        let surface: Surface
        let owner: String
        let revision: UUID
    }

    struct Command: Hashable {
        let verb: CommandVerb
        let ref: Ref
    }

    struct Dismissal {
        let command: Command
        let undoRef: Ref?
    }

    private(set) var context: Context?
    private(set) var page: Page?
    private(set) var failure: String?
    private(set) var loading = false
    private(set) var feedbackBusy = false
    var failedCommand: Command?
    private(set) var dismissals: [Dismissal] = []
    private var retryKeys: [Command: UUID] = [:]
    private var request: UUID?

    var pendingUndo: Ref? { dismissals.reversed().compactMap(\.undoRef).first }

    var visiblePage: Page? {
        guard var page else { return nil }
        let tracks = Set(dismissals.filter { $0.command.verb == .notInterested }.map(\.command.ref))
        let artists = Set(dismissals.filter { $0.command.verb == .lessFromArtist }.map(\.command.ref))
        for index in page.sections.indices {
            page.sections[index].cards.removeAll { card in
                card.feedbackRef.map(tracks.contains) == true
                    || card.feedbackArtistRef.map(artists.contains) == true
            }
        }
        return page
    }

    func load(
        _ context: Context,
        client: SoundsibleClient,
        station: ServerConnection,
        refresh: Bool,
        isCurrent: () -> Bool
    ) async {
        if self.context != context {
            self.context = context
            page = nil
            feedbackBusy = false
            failedCommand = nil
            dismissals = []
            retryKeys = [:]
        }
        let request = UUID()
        self.request = request
        loading = true
        failure = nil
        defer { if self.request == request { loading = false } }
        do {
            // Ask for regeneration once. Ordinary follow-up reads observe it.
            for attempt in 0...4 {
                if attempt > 0 { try await Task.sleep(for: .seconds(1 << attempt)) }
                guard !Task.isCancelled, self.request == request, isCurrent() else { return }
                let regenerate = refresh && attempt == 0
                let response = switch context.surface {
                case .discover: try await client.discoverPage(refresh: regenerate, using: station)
                case .newReleases: try await client.newReleasesPage(refresh: regenerate, using: station)
                }
                guard !Task.isCancelled, self.request == request, isCurrent() else { return }
                // A rebuilding station can answer with a placeholder before its next snapshot.
                if response.revalidating == true, var current = page,
                   current.sections.contains(where: { !$0.cards.isEmpty }) {
                    current.revalidating = true
                    current.notice = response.notice
                    page = current
                } else {
                    page = response
                }
                if response.revalidating != true { break }
            }
        } catch {
            guard !Task.isCancelled, self.request == request, isCurrent() else { return }
            failure = error.localizedDescription
        }
    }

    func send(
        _ command: Command,
        client: SoundsibleClient,
        station: ServerConnection,
        isCurrent: () -> Bool
    ) async throws {
        guard !feedbackBusy, isCurrent() else { return }
        let context = self.context
        feedbackBusy = true
        failedCommand = nil
        defer { if self.context == context { feedbackBusy = false } }
        let key = retryKeys[command, default: UUID()]
        retryKeys[command] = key
        let result = try await client.sendCommand(
            command.verb, CommandRequest(ref: command.ref), idempotencyKey: key, using: station
        )
        guard !Task.isCancelled, self.context == context, isCurrent() else { return }
        retryKeys.removeValue(forKey: command)
        if command.verb == .undoDiscoveryFeedback {
            if result.status == .done || result.status == .unchanged {
                dismissals.removeAll { $0.undoRef == command.ref }
            }
        } else if result.status == .done {
            dismissals.append(Dismissal(command: command, undoRef: result.undoRef))
        }
    }
}
