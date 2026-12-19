import Foundation
import SoundsibleContract
import SoundsibleCore
import UIKit

/// The station's Subsonic access: its address, the generated password
/// (shown once) and rotation or revocation.
@MainActor
@Observable
final class SubsonicSettingsModel {
    private(set) var loading = false
    private(set) var generatedPassword: String?
    private(set) var copied = false
    let runner = SettingsActionRunner()

    private var app: AppModel?

    func bind(_ app: AppModel) {
        self.app = app
    }

    func copy(_ text: String) {
        UIPasteboard.general.string = text
        copied = true
    }

    func refresh() async {
        guard let app, let station = app.session.pairedConnection else { return }
        loading = true
        defer { loading = false }
        await runner.perform(logLabel: "Subsonic status load") {
            try await app.stationSettings.refreshSubsonic(using: app.client, station: station)
        }
    }

    func rotatePassword() async {
        guard let app, let station = app.session.pairedConnection else { return }
        copied = false
        await runner.perform(logLabel: "Subsonic password rotation") { [self] in
            try await app.stationSettings.rotateSubsonic(using: app.client, station: station)
            generatedPassword = app.stationSettings.subsonicStatus?.password
        }
    }

    func revokePassword() async {
        guard let app, let station = app.session.pairedConnection else { return }
        generatedPassword = nil
        await runner.perform(logLabel: "Subsonic password revocation") {
            try await app.stationSettings.revokeSubsonic(using: app.client, station: station)
        }
    }
}
