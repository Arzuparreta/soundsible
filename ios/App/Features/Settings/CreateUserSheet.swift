import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The form that adds a station user.
struct CreateUserSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var displayName = ""
    @State private var password = ""
    @State private var role = "member"
    @State private var saving = false

    let onCreate: (String, String, String?, String) async -> Void

    var body: some View {
        NavigationStack {
            List {
                SettingsSection {
                    SettingsFieldRow(placeholder: StationMessages.shell("users.username"), text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SettingsFieldRow(placeholder: StationMessages.shell("users.displayName"), text: $displayName)
                    SecureField(StationMessages.shell("users.password"), text: $password)
                        .settingsRowChrome()
                    Picker(StationMessages.shell("users.role"), selection: $role) {
                        Text(StationMessages.shell("users.roleMember")).tag("member")
                        Text(StationMessages.shell("users.roleAdmin")).tag("admin")
                    }
                    .settingsRowChrome()
                }
            }
            .settingsScreen(StationMessages.shell("users.addTitle"))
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
