import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// What a page's cards and header can do beyond opening and playing: collection
/// edits, downloads, subscriptions, play-on-device, and the failure they share.
/// It decides what is offered; the renderer only draws it.
@MainActor
@Observable
final class PageInteractionController {
    var collectionControls = CollectionControls()
    var downloads = CatalogDownloadState()
    var remotePlaybackSelection: PlayOnDeviceSelection?
    var pendingCommands: Set<Ref> = []
    var actionFailure: String?
    @ObservationIgnored private weak var app: AppModel?

    /// The screen's app model; set by `pageInteractions` and by the renderer.
    func attach(_ app: AppModel) {
        self.app = app
    }

    // MARK: - What is offered

    func offersDownload(_ actions: [Action]) -> Bool {
        app?.session.capabilities.contains(.downloads) == true && actions.contains(.download)
    }

    /// The subscribe or unsubscribe verb a card or header may offer.
    func subscriptionVerb(_ actions: [Action]) -> CommandVerb? {
        guard let session = app?.session,
              session.capabilities.contains(.podcasts), session.canWriteLibrary else { return nil }
        if actions.contains(.subscribe) { return .subscribe }
        if actions.contains(.unsubscribe) { return .unsubscribe }
        return nil
    }

    /// Whether a discovery card may be dismissed or muted.
    var canSendFeedback: Bool { app?.session.canWriteLibrary == true }

    // MARK: - Doing it

    func requestDownload(_ ref: Ref, title: String, selection: String? = nil) {
        guard let app, let station = app.session.pairedConnection else { return }
        let session = app.session
        let generation = session.pairingGeneration
        let collectionStore = app.collectionStore
        downloads.request(
            ref,
            title: title,
            selection: selection,
            client: app.client,
            station: station,
            isCurrent: { session.pairingGeneration == generation && session.phase == .paired(station) },
            onSettled: { await collectionStore.refresh() },
            onError: { [weak self] message in self?.actionFailure = message }
        )
    }

    func changeSubscription(_ verb: CommandVerb, ref: Ref, afterChange: (() async -> Void)?) async {
        guard let app, pendingCommands.insert(ref).inserted else { return }
        defer { pendingCommands.remove(ref) }
        do {
            let result = try await app.accountSettings.changePodcastSubscription(verb, ref: ref)
            if result.status == .done || result.status == .unchanged {
                await afterChange?()
            }
        } catch is CancellationError {
            return
        } catch {
            actionFailure = error.localizedDescription
        }
    }
}

struct PageInteractionModifier: ViewModifier {
    @Bindable var interactions: PageInteractionController
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .onAppear { interactions.attach(model) }
            .collectionPresentation(interactions.collectionControls)
            .background {
                Color.clear
                    .playOnDevicePicker($interactions.remotePlaybackSelection)
            }
            .background {
                Color.clear
                    .modifier(
                        CatalogDownloadPresentation(
                            review: $interactions.downloads.review,
                            select: { review, candidate in
                                interactions.downloads.review = nil
                                interactions.requestDownload(review.ref, title: review.title, selection: candidate.selection)
                            },
                            disappear: {}
                        )
                    )
            }
            .errorAlert(message: $interactions.actionFailure)
    }
}

extension View {
    func pageInteractions(_ interactions: PageInteractionController) -> some View {
        modifier(PageInteractionModifier(interactions: interactions))
    }
}

struct StationUpdateBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.session.stationSession?.requiresUpdate == true {
            let text: String = switch model.session.stationSession {
            case .updateApp:
                String(localized: "Update Soundsible to connect to this station.")
            default:
                String(localized: "Update your Soundsible station server to connect.")
            }
            NoticeBanner(tone: .warning, message: text)
        }
    }
}
