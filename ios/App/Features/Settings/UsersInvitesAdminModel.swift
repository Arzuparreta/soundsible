import Foundation
import SoundsibleContract
import SoundsibleCore
import UIKit

/// Station users and invites: loading them and every admin action on them.
@MainActor
@Observable
final class UsersInvitesAdminModel {
    private(set) var loading = false
    var inviteLink: String?
    var resetPasswordUser: StationUserSummary?
    var newPasswordText = ""
    var deleteUserTarget: StationUserSummary?
    let runner = SettingsActionRunner()

    private var app: AppModel?

    func bind(_ app: AppModel) {
        self.app = app
    }

    func refresh() async {
        guard let app, let station = app.session.pairedConnection, app.session.isAdmin else { return }
        loading = true
        defer { loading = false }
        await runner.perform(logLabel: "Users/invites load") {
            try await app.stationSettings.refreshUsersAndInvites(using: app.client, station: station)
        }
    }

    func createInvite() async {
        await mutate(logLabel: "Invite create", failureMessage: StationMessages.shell("users.inviteFailed")) { app, station in
            let res = try await app.client.createStationInvite(using: station)
            self.inviteLink = res.url
            UIPasteboard.general.string = res.url
        }
    }

    func revokeInvite(_ invite: StationInviteSummary) async {
        await mutate(logLabel: "Invite revoke") { app, station in
            try await app.client.revokeStationInvite(inviteID: invite.id, using: station)
        }
    }

    func createUser(username: String, displayName: String, password: String?, role: String) async {
        await mutate(logLabel: "User create", failureMessage: StationMessages.shell("users.createFailed")) { app, station in
            _ = try await app.client.createStationUser(
                username: username,
                password: password,
                displayName: displayName.isEmpty ? nil : displayName,
                role: role,
                using: station
            )
        }
    }

    func toggleDisabled(_ user: StationUserSummary) async {
        await mutate(logLabel: "User update", failureMessage: StationMessages.shell("users.updateFailed")) { app, station in
            _ = try await app.client.updateStationUser(
                userID: user.id,
                disabled: !(user.disabled ?? false),
                using: station
            )
        }
    }

    func commitPasswordReset() {
        guard let target = resetPasswordUser else { return }
        let password = newPasswordText
        cancelPasswordReset()
        Task { await setUserPassword(target, password: password) }
    }

    func cancelPasswordReset() {
        resetPasswordUser = nil
        newPasswordText = ""
    }

    func revokeSessions(_ user: StationUserSummary) async {
        await mutate(logLabel: "Revoke user sessions") { app, station in
            try await app.client.revokeStationUserSessions(userID: user.id, using: station)
        }
    }

    func deleteUser(_ user: StationUserSummary) async {
        await mutate(logLabel: "Delete user", failureMessage: StationMessages.shell("users.deleteFailed")) { app, station in
            try await app.client.deleteStationUser(userID: user.id, using: station)
        }
    }

    private func setUserPassword(_ user: StationUserSummary, password: String) async {
        await mutate(logLabel: "User password update", failureMessage: StationMessages.shell("users.passwordFailed")) { app, station in
            _ = try await app.client.setStationUserPassword(
                userID: user.id,
                password: password.isEmpty ? nil : password,
                using: station
            )
        }
    }

    private func mutate(
        logLabel: String,
        failureMessage: String? = nil,
        operation: @MainActor (AppModel, ServerConnection) async throws -> Void
    ) async {
        guard let app, let station = app.session.pairedConnection else { return }
        let succeeded = await runner.perform(logLabel: logLabel, failureMessage: failureMessage) {
            try await operation(app, station)
        }
        if succeeded {
            await refresh()
        }
    }
}
