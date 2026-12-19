import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct AccountSettingsView: View {
    var body: some View {
        ScreenHost(make: AccountSettingsModel.init) { AccountSettingsViewContent(screen: $0) }
    }
}

private struct AccountSettingsViewContent: View {
    @Environment(AppModel.self) private var app

    let screen: AccountSettingsModel
    @State private var confirmSignOut = false
    @State private var confirmUnpair = false

    var body: some View {
        @Bindable var form = screen
        List {
            if let account = app.session.stationAccount {
                SettingsSection(StationMessages.shell("settings.group.profile")) {
                    SettingsValueRow(StationMessages.shell("account.name"), value: account.displayName)
                    SettingsValueRow(StationMessages.shell("account.username"), value: "@\(account.username)")
                    SettingsValueRow(StationMessages.shell("users.role"), value: stationRoleLabel(account.role))
                }

                SettingsSection(
                    StationMessages.shell("account.changeName"),
                    footer: StationMessages.shell("account.usernameHint")
                ) {
                    SettingsFieldRow(placeholder: StationMessages.shell("account.name"), text: $form.displayName)
                    SettingsFieldRow(placeholder: StationMessages.shell("account.username"), text: $form.username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SettingsActionRow(StationMessages.shell("common.save")) {
                        Task { await screen.saveProfile() }
                    }
                    .disabled(!screen.canSaveProfile)
                    if let notice = screen.profile.notice {
                        FormNoticeBanner(tone: notice.tone, message: notice.message)
                    }
                }

                SettingsSection(
                    StationMessages.shell("account.changePassword"),
                    footer: StationMessages.shell("account.passwordHint")
                ) {
                    RevealablePasswordField(
                        placeholder: StationMessages.shell("account.currentPassword"),
                        text: $form.currentPassword,
                        contentType: .password,
                        isRevealed: $form.showPasswords
                    )
                    .settingsRowChrome()
                    RevealablePasswordField(
                        placeholder: StationMessages.shell("password.new"),
                        text: $form.newPassword,
                        contentType: .newPassword,
                        isRevealed: $form.showPasswords
                    )
                    .settingsRowChrome()
                    RevealablePasswordField(
                        placeholder: StationMessages.shell("password.repeat"),
                        text: $form.repeatPassword,
                        contentType: .newPassword,
                        isRevealed: $form.showPasswords
                    )
                    .settingsRowChrome()
                    PasswordMismatchCaption(password: screen.newPassword, repeatPassword: screen.repeatPassword)
                    SettingsActionRow(StationMessages.shell("account.changePassword")) {
                        Task { await screen.savePassword() }
                    }
                    .disabled(!screen.canSavePassword)
                    if let notice = screen.password.notice {
                        FormNoticeBanner(tone: notice.tone, message: notice.message)
                    }
                }
            }

            SettingsSection {
                if app.session.stationAccount != nil {
                    SettingsActionRow(StationMessages.shell("account.signOut"), role: .destructive) {
                        confirmSignOut = true
                    }
                }
                SettingsActionRow(StationMessages.native("devices.unpairAction"), role: .destructive) {
                    confirmUnpair = true
                }
            }
        }
        .settingsScreen(StationMessages.shell("account.title"))
        .task {
            screen.bind(app)
            screen.syncProfileFields()
        }
        .onChange(of: app.session.stationAccount) { _, _ in screen.syncProfileFields() }
        .confirmationDialog(StationMessages.shell("account.signOut"), isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button(StationMessages.shell("account.signOut"), role: .destructive) {
                Task { await screen.signOut() }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: {
            Text(StationMessages.shell("account.signOutConfirm"))
        }
        .confirmationDialog(
            StationMessages.native("devices.unpairTitle"),
            isPresented: $confirmUnpair,
            titleVisibility: .visible
        ) {
            Button(StationMessages.native("devices.unpairAction"), role: .destructive) {
                Task { await screen.unpair() }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: {
            Text(StationMessages.native("devices.unpairNote"))
        }
    }
}
