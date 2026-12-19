import Foundation
import SoundsibleContract
import SoundsibleCore

/// The signed-in account's profile and password, and what to do about the
/// session: edits are held here until saved.
@MainActor
@Observable
final class AccountSettingsModel {
    var displayName = ""
    var username = ""
    var currentPassword = ""
    var newPassword = ""
    var repeatPassword = ""
    var showPasswords = false
    let profile = SettingsActionRunner()
    let password = SettingsActionRunner()

    private var app: AppModel?

    func bind(_ app: AppModel) {
        self.app = app
    }

    var canSaveProfile: Bool {
        !profile.isWorking && !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canSavePassword: Bool {
        !password.isWorking && !newPassword.isEmpty && newPassword == repeatPassword
    }

    func syncProfileFields() {
        guard let account = app?.session.stationAccount else { return }
        displayName = account.displayName
        username = account.username
    }

    func saveProfile() async {
        guard let app, let station = app.session.pairedConnection else { return }
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let succeeded = await profile.perform(
            logLabel: "Profile update",
            failureMessage: StationMessages.shell("account.nameFailed")
        ) {
            _ = try await app.client.updateProfile(
                displayName: trimmedName.isEmpty ? nil : trimmedName,
                username: trimmedUsername.isEmpty ? nil : trimmedUsername,
                using: station
            )
            await app.refreshSession()
        }
        if succeeded {
            profile.setInfo(StationMessages.shell("account.nameChanged"))
        }
    }

    func savePassword() async {
        guard let app else { return }
        guard newPassword == repeatPassword else {
            password.setError(StationMessages.shell("password.mismatch"))
            return
        }
        let succeeded = await password.perform(
            logLabel: "Password change",
            failureMessage: StationMessages.shell("account.passwordFailed")
        ) { [self] in
            let current = currentPassword.isEmpty ? nil : currentPassword
            try await app.changePassword(currentPassword: current, newPassword: newPassword)
            currentPassword = ""
            newPassword = ""
            repeatPassword = ""
        }
        if succeeded {
            password.setInfo(StationMessages.shell("account.passwordChanged"))
        }
    }

    func signOut() async {
        await app?.logout()
    }

    func unpair() async {
        await app?.unpair()
    }
}
