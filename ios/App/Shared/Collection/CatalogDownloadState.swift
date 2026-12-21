import Foundation
import SoundsibleContract
import SoundsibleCore
import SwiftUI

@MainActor
@Observable
final class CatalogDownloadState {
    var review: CatalogDownloadReview?
    private var pending: [Ref: UUID] = [:]
    private(set) var queued: Set<Ref> = []

    func isPending(_ ref: Ref) -> Bool { pending[ref] != nil }
    func isQueued(_ ref: Ref) -> Bool { queued.contains(ref) }
    func isActive(_ ref: Ref) -> Bool { isPending(ref) || isQueued(ref) }

    func clear() {
        review = nil
        pending.removeAll()
        queued.removeAll()
    }

    func request(
        _ ref: Ref, title: String, selection: String?,
        client: SoundsibleClient, station: ServerConnection,
        isCurrent: @escaping () -> Bool,
        onSettled: (@MainActor () async -> Void)? = nil,
        onError: @escaping (String) -> Void
    ) {
        guard !isPending(ref) else { return }
        let requestID = UUID()
        pending[ref] = requestID
        Task {
            defer {
                if pending[ref] == requestID { pending.removeValue(forKey: ref) }
            }
            guard pending[ref] == requestID, isCurrent() else { return }
            do {
                let verb: CommandVerb = selection == nil ? .download : .confirmCatalogDownload
                let result = try await client.sendCommand(
                    verb, CommandRequest(ref: ref, downloadSelection: selection), using: station
                )
                guard pending[ref] == requestID, isCurrent() else { return }
                guard result.verb == verb, result.ref == ref else {
                    throw SoundsibleError.transport("The station returned an unexpected download response.")
                }
                if selection != nil, result.status != .queued {
                    throw SoundsibleError.transport("The station did not queue the selected version.")
                }
                switch result.status {
                case .queued:
                    queued.insert(ref)
                case .done, .unchanged:
                    queued.remove(ref)
                    await onSettled?()
                case .needsReview:
                    if let candidates = result.downloadCandidates, !candidates.isEmpty {
                        review = CatalogDownloadReview(ref: ref, title: title, candidates: candidates)
                    } else {
                        onError(String(localized: "The station needs you to choose a recording."))
                    }
                default:
                    break
                }
            } catch is CancellationError {
                return
            } catch {
                if pending[ref] == requestID, isCurrent() { onError(error.localizedDescription) }
            }
        }
    }
}
