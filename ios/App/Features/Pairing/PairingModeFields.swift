import SoundsibleDesign
import SwiftUI

/// The fields each way of connecting asks for, under the station address.
struct PairingModeFields: View {
    @Bindable var form: PairingModel

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.density.spaceMd) {
            PairingTextField(
                label: nil,
                prompt: "http://192.168.1.40:5005",
                text: $form.serverAddress,
                contentType: .URL,
                keyboard: .URL
            )
            switch form.entryMode {
            case .code: code
            case .signIn: signIn
            case .invite: invite
            case .token: token
            }
        }
    }

    private var code: some View {
        PairingTextField(
            label: StationMessages.shell("pairDevice.codeLabel"),
            prompt: "",
            text: $form.code,
            capitalization: .characters
        )
    }

    @ViewBuilder
    private var signIn: some View {
        PairingTextField(
            label: StationMessages.shell("login.username"),
            prompt: "",
            text: $form.username,
            contentType: .username
        )
        PairingSecretField(
            label: StationMessages.shell("login.password"),
            text: $form.password,
            contentType: .password,
            isRevealed: $form.showPassword
        )
    }

    private var token: some View {
        PairingSecretField(
            label: StationMessages.native("auth.manualHeader"),
            text: $form.manualToken,
            isRevealed: $form.showPassword
        )
    }

    @ViewBuilder
    private var invite: some View {
        PairingTextField(
            label: StationMessages.native("auth.inviteToken"),
            prompt: "",
            text: $form.inviteInput
        )
        HStack(spacing: theme.density.spaceMd) {
            Button(StationMessages.native("auth.inviteVerify")) {
                Task { await form.verifyInvite() }
            }
            .font(theme.font(.label, weight: .semibold))
            .foregroundStyle(theme.accentColor)
            .disabled(!form.canVerifyInvite)
            Spacer(minLength: 0)
            if form.isCheckingInvite {
                ProgressView()
            } else if form.inviteValid == true {
                StatusTag(StationMessages.native("auth.inviteValid"), tone: .success, systemImage: "checkmark.circle")
            } else if form.inviteValid == false {
                StatusTag(StationMessages.shell("invite.invalidTitle"), tone: .danger, systemImage: "xmark.circle")
            }
        }
        if form.inviteValid != false {
            PairingTextField(
                label: StationMessages.shell("invite.username"),
                prompt: "",
                text: $form.username,
                contentType: .username
            )
            PairingSecretField(
                label: StationMessages.shell("invite.password"),
                text: $form.password,
                contentType: .newPassword,
                isRevealed: $form.showPassword
            )
            PairingSecretField(
                label: StationMessages.shell("password.repeat"),
                text: $form.repeatPassword,
                contentType: .newPassword,
                isRevealed: $form.showPassword
            )
            if !form.repeatPassword.isEmpty && form.password != form.repeatPassword {
                Text(StationMessages.shell("password.mismatch"))
                    .font(theme.font(.caption))
                    .foregroundStyle(theme.palette.danger.swiftUIColor)
            }
            Text(StationMessages.shell("invite.passwordHint"))
                .font(theme.font(.caption))
                .foregroundStyle(theme.palette.inkTertiary.swiftUIColor)
        }
    }
}
