import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
@testable import Soundsible

/// Snapshot cases owned by the wave-3 settings slice. Fixtures for them go in
/// `Snapshots/Fixtures/settings/`.
extension SnapshotCatalog {
    @MainActor
    static let settings: [SnapshotCase] = [
        SnapshotCase(name: "settings-root") {
            SettingsSnapshots.screen { SettingsView() }
        },
        SnapshotCase(name: "settings-appearance") {
            SettingsSnapshots.screen { AppearanceSettingsView() }
        },
        SnapshotCase(name: "settings-devices") {
            SettingsSnapshots.screen {
                DevicesSettingsView(screen: DevicesSettingsModel(fixture: SettingsSnapshots.pairedDevices))
            }
        },
        SnapshotCase(name: "settings-downloads") {
            SettingsSnapshots.screen {
                DownloadsSettingsView(screen: DownloadsSettingsModel(fixture: SettingsSnapshots.downloaderPreferences))
            }
        },
    ]
}

/// A paired app model with the fixture session, and the settings screens in a
/// navigation stack under the app's theme.
@MainActor
private enum SettingsSnapshots {
    static let app: AppModel = {
        let connection = ServerConnection(
            baseURL: URL(string: "http://192.168.1.20:5005") ?? URL(fileURLWithPath: "/"),
            token: "snapshot-token",
            label: "Living room"
        )
        let tokens = InMemoryTokenStore()
        try? tokens.save(connection)
        let app = AppModel(tokenStore: tokens)
        app.session.beginPairing(connection)
        if let session = try? decode(SessionResponse.self, "settings-session") {
            app.session.adopt(.compatible(session))
        }
        return app
    }()

    static var pairedDevices: [PairedDeviceSummary] {
        (try? decode([PairedDeviceSummary].self, "settings-paired-devices")) ?? []
    }

    static var downloaderPreferences: DownloaderPreferences? {
        try? decode(DownloaderPreferences.self, "settings-downloader-preferences")
    }

    static func screen<Content: View>(@ViewBuilder _ content: () -> Content) -> AnyView {
        AnyView(
            NavigationStack { content() }
                .environment(app)
                .environment(app.offline)
                .environment(app.preferences)
                .soundsibleTheme()
        )
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, _ name: String) throws -> Value {
        guard let url = Bundle(for: SnapshotTests.self).url(forResource: name, withExtension: "json") else {
            throw SnapshotError.missingFixture("\(name).json")
        }
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
}
