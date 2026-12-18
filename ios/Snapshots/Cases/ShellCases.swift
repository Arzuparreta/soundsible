import SoundsibleCore
import SoundsibleDesign
import SwiftUI
@testable import Soundsible

/// Snapshot cases owned by the wave-3 shell slice. Fixtures for them go in
/// `Snapshots/Fixtures/shell/`.
extension SnapshotCatalog {
    @MainActor
    static let shell: [SnapshotCase] = [
        SnapshotCase(name: "pairing-code") {
            AnyView(PairingScreen(form: pairingModel(mode: .code)).soundsibleTheme())
        },
        SnapshotCase(name: "pairing-signin-error") {
            AnyView(
                PairingScreen(form: pairingModel(mode: .signIn, error: "That username or password did not work."))
                    .soundsibleTheme()
            )
        },
        SnapshotCase(name: "pairing-invite") {
            AnyView(PairingScreen(form: pairingModel(mode: .invite)).soundsibleTheme())
        },
        SnapshotCase(name: "tab-bar-settings") {
            AnyView(
                NavigationStack {
                    TabBarSettingsContent(
                        tabs: .constant([.home, .favourites, .search, .settings]),
                        available: AppTabID.allCases
                    )
                }
                .soundsibleTheme()
            )
        },
    ]

    @MainActor
    private static func pairingModel(mode: PairingEntryMode, error: String? = nil) -> PairingModel {
        let tokens = InMemoryTokenStore()
        let session = StationSessionStore(tokenStore: tokens)
        let client = SoundsibleClient(transport: URLSessionTransport(), tokenStore: tokens)
        let model = PairingModel(session: session, client: client, offline: OfflineStore.shared)
        model.serverAddress = "http://192.168.1.40:5005"
        model.entryMode = mode
        switch mode {
        case .code: model.code = "K7QX-4M2P"
        case .signIn:
            model.username = "ana"
            model.password = "correct horse"
        case .invite: model.inviteInput = "soundsible://invite/8f3a2c"
        case .token: break
        }
        session.lastError = error
        return model
    }
}
