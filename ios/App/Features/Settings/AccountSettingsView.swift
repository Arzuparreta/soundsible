import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

struct AccountSettingsView: View {
    @Environment(AppModel.self) private var model

    @State private var displayName = ""
    @State private var username = ""
    @State private var profileRunner = SettingsActionRunner()

    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var repeatPassword = ""
    @State private var showPasswords = false
    @State private var passwordRunner = SettingsActionRunner()

    @State private var confirmSignOut = false
    @State private var confirmUnpair = false

    var body: some View {
        Form {
            if let account = model.session.stationAccount {
                Section {
                    LabeledContent(StationMessages.shell("account.name"), value: account.displayName)
                    LabeledContent(StationMessages.shell("account.username"), value: "@\(account.username)")
                    LabeledContent(StationMessages.shell("users.role"), value: stationRoleLabel(account.role))
                } header: {
                    Text(StationMessages.shell("settings.group.profile"))
                }

                Section {
                    TextField(StationMessages.shell("account.name"), text: $displayName)
                    TextField(StationMessages.shell("account.username"), text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button(StationMessages.shell("common.save")) {
                        Task { await saveProfile() }
                    }
                    .disabled(profileRunner.isWorking || displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let notice = profileRunner.notice {
                        FormNoticeBanner(tone: notice.tone, message: notice.message)
                    }
                } header: {
                    Text(StationMessages.shell("account.changeName"))
                } footer: {
                    Text(StationMessages.shell("account.usernameHint"))
                }

                Section {
                    RevealablePasswordField(
                        placeholder: StationMessages.shell("account.currentPassword"),
                        text: $currentPassword,
                        contentType: .password,
                        isRevealed: $showPasswords
                    )
                    RevealablePasswordField(
                        placeholder: StationMessages.shell("password.new"),
                        text: $newPassword,
                        contentType: .newPassword,
                        isRevealed: $showPasswords
                    )
                    RevealablePasswordField(
                        placeholder: StationMessages.shell("password.repeat"),
                        text: $repeatPassword,
                        contentType: .newPassword,
                        isRevealed: $showPasswords
                    )

                    PasswordMismatchCaption(password: newPassword, repeatPassword: repeatPassword)

                    Button(StationMessages.shell("account.changePassword")) {
                        Task { await savePassword() }
                    }
                    .disabled(passwordRunner.isWorking || newPassword.isEmpty || newPassword != repeatPassword)

                    if let notice = passwordRunner.notice {
                        FormNoticeBanner(tone: notice.tone, message: notice.message)
                    }
                } header: {
                    Text(StationMessages.shell("account.changePassword"))
                } footer: {
                    Text(StationMessages.shell("account.passwordHint"))
                }
            }

            Section {
                if model.session.stationAccount != nil {
                    Button(StationMessages.shell("account.signOut"), role: .destructive) {
                        confirmSignOut = true
                    }
                }
                Button(StationMessages.native("devices.unpairAction"), role: .destructive) {
                    confirmUnpair = true
                }
            }
        }
        .navigationTitle(StationMessages.shell("account.title"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: syncProfileFields)
        .onChange(of: model.session.stationAccount) { _, _ in syncProfileFields() }
        .confirmationDialog(StationMessages.shell("account.signOut"), isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button(StationMessages.shell("account.signOut"), role: .destructive) {
                Task { await model.logout() }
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
                Task { await model.unpair() }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: {
            Text(StationMessages.native("devices.unpairNote"))
        }
    }

    private func syncProfileFields() {
        guard let account = model.session.stationAccount else { return }
        displayName = account.displayName
        username = account.username
    }

    private func saveProfile() async {
        guard let station = model.session.pairedConnection else { return }
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let succeeded = await profileRunner.perform(
            logLabel: "Profile update",
            failureMessage: StationMessages.shell("account.nameFailed")
        ) {
            _ = try await model.client.updateProfile(
                displayName: trimmedName.isEmpty ? nil : trimmedName,
                username: trimmedUsername.isEmpty ? nil : trimmedUsername,
                using: station
            )
            await model.refreshSession()
        }
        if succeeded {
            profileRunner.setInfo(StationMessages.shell("account.nameChanged"))
        }
    }

    private func savePassword() async {
        guard newPassword == repeatPassword else {
            passwordRunner.setError(StationMessages.shell("password.mismatch"))
            return
        }
        let succeeded = await passwordRunner.perform(
            logLabel: "Password change",
            failureMessage: StationMessages.shell("account.passwordFailed")
        ) {
            let current = currentPassword.isEmpty ? nil : currentPassword
            try await model.changePassword(currentPassword: current, newPassword: newPassword)
            currentPassword = ""
            newPassword = ""
            repeatPassword = ""
        }
        if succeeded {
            passwordRunner.setInfo(StationMessages.shell("account.passwordChanged"))
        }
    }
}
