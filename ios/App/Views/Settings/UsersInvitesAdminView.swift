import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

struct UsersInvitesAdminView: View {
    @Environment(AppModel.self) private var model
    @Environment(StationSettingsStore.self) private var stationSettings

    @State private var loading = false
    @State private var errorMessage: String?
    @State private var inviteLink: String?
    @State private var showingCreateUser = false
    @State private var resetPasswordUser: StationUserSummary?
    @State private var newPasswordText = ""
    @State private var deleteUserTarget: StationUserSummary?

    private var connection: ServerConnection? {
        guard case let .paired(station) = model.phase else { return nil }
        return station
    }

    var body: some View {
        Form {
            if model.isAdmin {
                invitesSection
                usersSection
            } else {
                Section {
                    NoticeBanner(tone: .warning, message: StationMessages.shell("users.adminOnly"))
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }

            if let errorMessage {
                Section {
                    NoticeBanner(tone: .danger, message: errorMessage)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
        }
        .navigationTitle(StationMessages.shell("users.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .refreshable { await refresh() }
        .sheet(isPresented: $showingCreateUser) {
            CreateUserSheet { username, displayName, password, role in
                await createUser(username: username, displayName: displayName, password: password, role: role)
            }
        }
        .alert(
            StationMessages.shell("users.resetPasswordTitle", params: ["name": resetPasswordUser?.displayName ?? ""]),
            isPresented: Binding(
                get: { resetPasswordUser != nil },
                set: { if !$0 { resetPasswordUser = nil; newPasswordText = "" } }
            )
        ) {
            SecureField(StationMessages.shell("users.password"), text: $newPasswordText)
            Button(StationMessages.shell("common.save")) {
                if let target = resetPasswordUser {
                    let password = newPasswordText
                    resetPasswordUser = nil
                    newPasswordText = ""
                    Task { await setUserPassword(target, password: password) }
                }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {
                resetPasswordUser = nil
                newPasswordText = ""
            }
        }
        .confirmationDialog(
            StationMessages.shell("users.deleteTitle", params: ["name": deleteUserTarget?.displayName ?? ""]),
            isPresented: Binding(
                get: { deleteUserTarget != nil },
                set: { if !$0 { deleteUserTarget = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleteUserTarget
        ) { user in
            Button(StationMessages.shell("users.deleteTitle", params: ["name": user.displayName]), role: .destructive) {
                Task { await deleteUser(user) }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: { _ in
            Text(StationMessages.shell("users.deleteMsg"))
        }
    }

    private var invitesSection: some View {
        Section {
            Button(StationMessages.shell("users.invite")) {
                Task { await createInvite() }
            }

            if let inviteLink, !inviteLink.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(inviteLink)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    HStack {
                        Button(StationMessages.shell("pairDevice.copy")) {
                            UIPasteboard.general.string = inviteLink
                        }
                        if let url = URL(string: inviteLink) {
                            ShareLink(item: url)
                        }
                    }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
                }
            }

            let activeInvites = stationSettings.invites.filter { !$0.used && !$0.revoked }
            ForEach(activeInvites, id: \.id) { invite in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(invite.displayName ?? invite.role.capitalized)
                            .font(.subheadline.weight(.medium))
                        Text(invite.expiresAt)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(StationMessages.native("users.revokeInvite"), role: .destructive) {
                        Task { await revokeInvite(invite) }
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                }
            }
        } header: {
            Text(StationMessages.native("users.invites"))
        } footer: {
            Text(StationMessages.shell("users.inviteHint"))
        }
    }

    @ViewBuilder
    private var usersSection: some View {
        Section {
            Button {
                showingCreateUser = true
            } label: {
                Label(StationMessages.shell("users.addTitle"), systemImage: "person.badge.plus")
            }

            if loading && stationSettings.usersResponse == nil {
                ProgressView(StationMessages.shell("common.loading"))
            }

            ForEach(stationSettings.usersResponse?.users ?? [], id: \.id) { user in
                userRow(user)
            }
        } header: {
            Text(StationMessages.shell("users.title"))
        } footer: {
            Text(StationMessages.shell("users.intro"))
        }
    }

    private func userRow(_ user: StationUserSummary) -> some View {
        let isSelf = user.id == model.stationAccount?.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(user.displayName)
                        .font(.body.weight(.semibold))
                    Text("@\(user.username)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                StatusTag(
                    user.role == "admin" ? StationMessages.shell("users.roleAdmin") : StationMessages.shell("users.roleMember"),
                    tone: user.role == "admin" ? .accent : .neutral
                )
                if user.disabled == true {
                    StatusTag(StationMessages.shell("users.disabled"), tone: .danger)
                }
            }

            HStack(spacing: 12) {
                Button(StationMessages.shell("users.setPassword")) {
                    resetPasswordUser = user
                }
                .buttonStyle(.borderless)

                Button(StationMessages.native("users.revokeSessions")) {
                    Task { await revokeSessions(user) }
                }
                .buttonStyle(.borderless)

                if !isSelf {
                    let isDisabled = user.disabled == true
                    Button(StationMessages.shell(isDisabled ? "users.enable" : "users.disable")) {
                        Task { await toggleDisabled(user) }
                    }
                    .buttonStyle(.borderless)

                    Button(role: .destructive) {
                        deleteUserTarget = user
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                }
            }
            .font(.caption)
        }
        .padding(.vertical, 2)
    }

    private func refresh() async {
        guard let station = connection, model.isAdmin else { return }
        loading = true
        defer { loading = false }
        do {
            try await stationSettings.refreshUsersAndInvites(using: model.client, station: station)
            errorMessage = nil
        } catch {
            Log.network.error("Users/invites load failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func createInvite() async {
        guard let station = connection else { return }
        do {
            let res = try await model.client.createStationInvite(using: station)
            inviteLink = res.url
            UIPasteboard.general.string = res.url
            await refresh()
        } catch {
            Log.network.error("Invite create failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = StationMessages.shell("users.inviteFailed")
        }
    }

    private func revokeInvite(_ invite: StationInviteSummary) async {
        guard let station = connection else { return }
        do {
            try await model.client.revokeStationInvite(inviteID: invite.id, using: station)
            await refresh()
        } catch {
            Log.network.error("Invite revoke failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func createUser(username: String, displayName: String, password: String?, role: String) async {
        guard let station = connection else { return }
        do {
            _ = try await model.client.createStationUser(
                username: username,
                password: password,
                displayName: displayName.isEmpty ? nil : displayName,
                role: role,
                using: station
            )
            await refresh()
        } catch {
            Log.network.error("User create failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = StationMessages.shell("users.createFailed")
        }
    }

    private func toggleDisabled(_ user: StationUserSummary) async {
        guard let station = connection else { return }
        do {
            _ = try await model.client.updateStationUser(
                userID: user.id,
                disabled: !(user.disabled ?? false),
                using: station
            )
            await refresh()
        } catch {
            Log.network.error("User update failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = StationMessages.shell("users.updateFailed")
        }
    }

    private func setUserPassword(_ user: StationUserSummary, password: String) async {
        guard let station = connection else { return }
        do {
            _ = try await model.client.setStationUserPassword(
                userID: user.id,
                password: password.isEmpty ? nil : password,
                using: station
            )
            await refresh()
        } catch {
            Log.network.error("User password update failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = StationMessages.shell("users.passwordFailed")
        }
    }

    private func revokeSessions(_ user: StationUserSummary) async {
        guard let station = connection else { return }
        do {
            try await model.client.revokeStationUserSessions(userID: user.id, using: station)
            await refresh()
        } catch {
            Log.network.error("Revoke user sessions failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func deleteUser(_ user: StationUserSummary) async {
        guard let station = connection else { return }
        do {
            try await model.client.deleteStationUser(userID: user.id, using: station)
            await refresh()
        } catch {
            Log.network.error("Delete user failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = StationMessages.shell("users.deleteFailed")
        }
    }
}

private struct CreateUserSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var displayName = ""
    @State private var password = ""
    @State private var role = "member"
    @State private var saving = false

    let onCreate: (String, String, String?, String) async -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField(StationMessages.shell("users.username"), text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField(StationMessages.shell("users.displayName"), text: $displayName)
                SecureField(StationMessages.shell("users.password"), text: $password)
                Picker(StationMessages.shell("users.role"), selection: $role) {
                    Text(StationMessages.shell("users.roleMember")).tag("member")
                    Text(StationMessages.shell("users.roleAdmin")).tag("admin")
                }
            }
            .navigationTitle(StationMessages.shell("users.addTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.shell("common.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(StationMessages.native("users.create")) {
                        saving = true
                        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let pw = password.isEmpty ? nil : password
                        Task {
                            await onCreate(trimmedUser, trimmedDisplay, pw, role)
                            saving = false
                            dismiss()
                        }
                    }
                    .disabled(saving || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
