import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct LyricsReader: View {
    private enum LoadState {
        case loading
        case document(LyricsDocument)
        case notFound
        case unavailable
        case failed
    }

    let load: (Bool) async throws -> LyricsDocument
    let initialRefresh: Bool
    let canWrite: Bool
    let save: (Int?) async throws -> Int?
    let seek: (Double) -> Void

    private let design = DesignAppearance()
    @State private var state = LoadState.loading
    @State private var attempt = 0

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView {
                    Text(StationMessages.main("lyricsPanel.loading"))
                }
            case .unavailable:
                status(StationMessages.main("lyricsPanel.unavailable"), canRetry: true)
            case .notFound:
                status(StationMessages.main("lyricsPanel.notFound"))
            case .failed:
                status(StationMessages.main("lyricsPanel.error"), canRetry: true)
            case let .document(document):
                if document.instrumental {
                    status(StationMessages.main("lyricsPanel.instrumental"), credit: document.credit)
                } else if !document.displayLines.isEmpty {
                    TimedLyricsView(document: document, canWrite: canWrite, save: save, seek: seek)
                } else if let plain = document.plain, !plain.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            Text(plain)
                                .font(design.font(.h3))
                                .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                                .textSelection(.enabled)
                            LyricsCredit(credit: document.credit)
                        }
                        .frame(maxWidth: 560, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .padding(24)
                    }
                } else {
                    status(StationMessages.main("lyricsPanel.notFound"), credit: document.credit)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: attempt) { await lookup() }
    }

    private func status(_ message: String, canRetry: Bool = false, credit: String? = nil) -> some View {
        VStack(spacing: 12) {
            Text(message)
                .font(design.font(.body))
                .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                .multilineTextAlignment(.center)
            if canRetry {
                ActionButton(StationMessages.main("lyricsPanel.retry"), icon: .refresh) {
                    state = .loading
                    attempt += 1
                }
            }
            LyricsCredit(credit: credit)
        }
        .padding()
    }

    private func lookup() async {
        let deadline = ContinuousClock.now + .seconds(60)
        var delay = Duration.milliseconds(750)
        var refreshNext = initialRefresh
        do {
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                let document = try await load(refreshNext)
                refreshNext = false
                try Task.checkCancellation()
                switch document.status {
                case .ready:
                    state = .document(document)
                    if !document.enriching {
                        return
                    }
                    try await Task.sleep(until: min(deadline, ContinuousClock.now + .seconds(2)), clock: .continuous)
                case .notFound:
                    state = .notFound
                    return
                case .unavailable:
                    state = .unavailable
                    return
                case .pending:
                    try await Task.sleep(until: min(deadline, ContinuousClock.now + delay), clock: .continuous)
                    delay = .milliseconds(1500)
                }
            }
            try Task.checkCancellation()
            if case .loading = state {
                state = .unavailable
            }
        } catch {
            if !Task.isCancelled { state = .failed }
        }
    }
}
