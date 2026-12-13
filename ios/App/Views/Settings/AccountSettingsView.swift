import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

struct AccountSettingsView: View {
    @Environment(AppModel.self) private var model

    @State private var displayName = ""
    @State private var username = ""
    @State private var profileMessage: String?
    @State private var profileFailed = false
    @State private var savingProfile = false

    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var repeatPassword = ""
    @State private var showPasswords = false
    @State private var passwordMessage: String?
    @State private var passwordFailed = false
    @State private var savingPassword = false

    @State private var confirmSignOut = false
    @State private var confirmUnpair = false

    var body: some View {
        Form {
            if let account = model.stationAccount {
                Section {
                    LabeledContent(StationMessages.shell("account.name"), value: account.displayName)
                    LabeledContent(StationMessages.shell("account.username"), value: "@\(account.username)")
                    LabeledContent(StationMessages.shell("users.role"), value: roleLabel(account.role))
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
                    .disabled(savingProfile || displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let profileMessage {
                        NoticeBanner(tone: profileFailed ? .danger : .info, message: profileMessage)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                } header: {
                    Text(StationMessages.shell("account.changeName"))
                } footer: {
                    Text(StationMessages.shell("account.usernameHint"))
                }

                Section {
                    passwordField(StationMessages.shell("account.currentPassword"), text: $currentPassword, type: .password)
                    passwordField(StationMessages.shell("password.new"), text: $newPassword, type: .newPassword)
                    passwordField(StationMessages.shell("password.repeat"), text: $repeatPassword, type: .newPassword)

                    if !repeatPassword.isEmpty && newPassword != repeatPassword {
                        Text(StationMessages.shell("password.mismatch"))
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    Button(StationMessages.shell("account.changePassword")) {
                        Task { await savePassword() }
                    }
                    .disabled(savingPassword || newPassword.isEmpty || newPassword != repeatPassword)

                    if let passwordMessage {
                        NoticeBanner(tone: passwordFailed ? .danger : .info, message: passwordMessage)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                } header: {
                    Text(StationMessages.shell("account.changePassword"))
                } footer: {
                    Text(StationMessages.shell("account.passwordHint"))
                }
            }

            Section {
                if model.stationAccount != nil {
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
        .onChange(of: model.stationAccount) { _, _ in syncProfileFields() }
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

    @ViewBuilder
    private func passwordField(_ placeholder: String, text: Binding<String>, type: UITextContentType) -> some View {
        HStack {
            if showPasswords {
                TextField(placeholder, text: text)
                    .textContentType(type)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } else {
                SecureField(placeholder, text: text)
                    .textContentType(type)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Button {
                showPasswords.toggle()
            } label: {
                Image(systemName: showPasswords ? "eye.slash" : "eye")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(StationMessages.shell(showPasswords ? "password.hide" : "password.show"))
            }
            .buttonStyle(.borderless)
        }
    }

    private func roleLabel(_ role: String) -> String {
        role == "admin"
            ? StationMessages.shell("users.roleAdmin")
            : StationMessages.shell("users.roleMember")
    }

    private func syncProfileFields() {
        guard let account = model.stationAccount else { return }
        displayName = account.displayName
        username = account.username
    }

    private func saveProfile() async {
        guard case let .paired(station) = model.phase else { return }
        savingProfile = true
        profileFailed = false
        profileMessage = nil
        defer { savingProfile = false }
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await model.client.updateProfile(
                displayName: trimmedName.isEmpty ? nil : trimmedName,
                username: trimmedUsername.isEmpty ? nil : trimmedUsername,
                using: station
            )
            await model.refreshSession()
            profileMessage = StationMessages.shell("account.nameChanged")
        } catch {
            Log.network.error("Profile update failed: \(error.localizedDescription, privacy: .public)")
            profileFailed = true
            profileMessage = StationMessages.shell("account.nameFailed")
        }
    }

    private func savePassword() async {
        guard newPassword == repeatPassword else {
            passwordFailed = true
            passwordMessage = StationMessages.shell("password.mismatch")
            return
        }
        savingPassword = true
        passwordFailed = false
        passwordMessage = nil
        defer { savingPassword = false }
        do {
            let current = currentPassword.isEmpty ? nil : currentPassword
            try await model.changePassword(currentPassword: current, newPassword: newPassword)
            currentPassword = ""
            newPassword = ""
            repeatPassword = ""
            passwordMessage = StationMessages.shell("account.passwordChanged")
        } catch {
            Log.network.error("Password change failed: \(error.localizedDescription, privacy: .public)")
            passwordFailed = true
            passwordMessage = StationMessages.shell("account.passwordFailed")
        }
    }
}
