import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

struct UsersInvitesAdminView: View {
    var body: some View {
        ScreenHost(make: UsersInvitesAdminModel.init) { UsersInvitesAdminViewContent(screen: $0) }
    }
}

private struct UsersInvitesAdminViewContent: View {
    @Environment(AppModel.self) private var app

    let screen: UsersInvitesAdminModel
    @State private var showingCreateUser = false

    var body: some View {
        @Bindable var form = screen
        List {
            if app.session.isAdmin {
                invitesSection
                usersSection
            } else {
                SettingsSection {
                    FormNoticeBanner(tone: .warning, message: StationMessages.shell("users.adminOnly"))
                }
            }

            SettingsNoticeSection(notice: screen.runner.notice)
        }
        .settingsScreen(StationMessages.shell("users.title"))
        .task {
            screen.bind(app)
            await screen.refresh()
        }
        .refreshable { await screen.refresh() }
        .sheet(isPresented: $showingCreateUser) {
            CreateUserSheet { username, displayName, password, role in
                await screen.createUser(username: username, displayName: displayName, password: password, role: role)
            }
        }
        .alert(
            StationMessages.shell("users.resetPasswordTitle", params: ["name": screen.resetPasswordUser?.displayName ?? ""]),
            isPresented: Binding(
                get: { screen.resetPasswordUser != nil },
                set: { if !$0 { screen.cancelPasswordReset() } }
            )
        ) {
            SecureField(StationMessages.shell("users.password"), text: $form.newPasswordText)
            Button(StationMessages.shell("common.save")) { screen.commitPasswordReset() }
            Button(StationMessages.shell("common.cancel"), role: .cancel) { screen.cancelPasswordReset() }
        }
        .confirmationDialog(
            StationMessages.shell("users.deleteTitle", params: ["name": screen.deleteUserTarget?.displayName ?? ""]),
            isPresented: .isPresent($form.deleteUserTarget),
            titleVisibility: .visible,
            presenting: screen.deleteUserTarget
        ) { user in
            Button(StationMessages.shell("users.deleteTitle", params: ["name": user.displayName]), role: .destructive) {
                Task { await screen.deleteUser(user) }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: { _ in
            Text(StationMessages.shell("users.deleteMsg"))
        }
    }

    private var invitesSection: some View {
        SettingsSection(StationMessages.native("users.invites"), footer: StationMessages.shell("users.inviteHint")) {
            SettingsActionRow(StationMessages.shell("users.invite")) {
                Task { await screen.createInvite() }
            }

            if let inviteLink = screen.inviteLink, !inviteLink.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(inviteLink)
                        .themedFont(.mono)
                        .textSelection(.enabled)
                    HStack {
                        Button(StationMessages.shell("pairDevice.copy")) {
                            UIPasteboard.general.string = inviteLink
                        }
                        if let url = URL(string: inviteLink) {
                            ShareLink(item: url)
                        }
                    }
                    .themedFont(.label, ink: .accent)
                    .buttonStyle(.borderless)
                }
                .settingsRowChrome()
            }

            let activeInvites = app.stationSettings.invites.filter { !$0.used && !$0.revoked }
            ForEach(activeInvites, id: \.id) { invite in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(invite.displayName ?? invite.role.capitalized)
                            .themedFont(.label, weight: .medium)
                        Text(invite.expiresAt)
                            .themedFont(.caption, ink: .secondary)
                    }
                    Spacer()
                    Button(StationMessages.native("users.revokeInvite"), role: .destructive) {
                        Task { await screen.revokeInvite(invite) }
                    }
                    .themedFont(.caption, ink: .danger)
                    .buttonStyle(.borderless)
                }
                .settingsRowChrome()
            }
        }
    }

    private var usersSection: some View {
        SettingsSection(StationMessages.shell("users.title"), footer: StationMessages.shell("users.intro")) {
            SettingsActionRow(StationMessages.shell("users.addTitle")) {
                showingCreateUser = true
            }

            if screen.loading && app.stationSettings.usersResponse == nil {
                SettingsLoadingRow()
            }

            ForEach(app.stationSettings.usersResponse?.users ?? [], id: \.id) { user in
                userRow(user)
            }
        }
    }

    private func userRow(_ user: StationUserSummary) -> some View {
        let isSelf = user.id == app.session.stationAccount?.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(user.displayName).themedFont(.title, weight: .semibold)
                    Text("@\(user.username)").themedFont(.caption, ink: .secondary)
                }
                Spacer()
                StatusTag(stationRoleLabel(user.role), tone: user.role == "admin" ? .accent : .neutral)
                if user.disabled == true {
                    StatusTag(StationMessages.shell("users.disabled"), tone: .danger)
                }
            }

            HStack(spacing: 12) {
                Button(StationMessages.shell("users.setPassword")) {
                    screen.resetPasswordUser = user
                }
                .buttonStyle(.borderless)

                Button(StationMessages.native("users.revokeSessions")) {
                    Task { await screen.revokeSessions(user) }
                }
                .buttonStyle(.borderless)

                if !isSelf {
                    let isDisabled = user.disabled == true
                    Button(StationMessages.shell(isDisabled ? "users.enable" : "users.disable")) {
                        Task { await screen.toggleDisabled(user) }
                    }
                    .buttonStyle(.borderless)

                    Button(role: .destructive) {
                        screen.deleteUserTarget = user
                    } label: {
                        IconView(.trash)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(StationMessages.shell("users.deleteTitle", params: ["name": user.displayName]))
                }
            }
            .themedFont(.caption, ink: .accent)
        }
        .padding(.vertical, 2)
        .settingsRowChrome()
    }
}
