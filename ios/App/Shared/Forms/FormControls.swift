import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

struct BusyPillOverlay: View {
    var accessibilityLabel: String? = nil

    var body: some View {
        ProgressView()
            .accessibilityLabel(accessibilityLabel ?? StationMessages.shell("common.loading"))
            .padding()
            .background(.regularMaterial, in: .capsule)
            .padding()
            .allowsHitTesting(false)
    }
}

struct RevealablePasswordField: View {
    let placeholder: String
    @Binding var text: String
    let contentType: UITextContentType
    @Binding var isRevealed: Bool

    var body: some View {
        HStack {
            Group {
                if isRevealed {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textContentType(contentType)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .themedFont(.body)

            Button {
                isRevealed.toggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(StationMessages.shell(isRevealed ? "password.hide" : "password.show"))
            }
            .buttonStyle(.borderless)
        }
    }
}

struct PasswordMismatchCaption: View {
    let password: String
    let repeatPassword: String

    var body: some View {
        if !repeatPassword.isEmpty && password != repeatPassword {
            Text(StationMessages.shell("password.mismatch"))
                .themedFont(.caption, ink: .danger)
        }
    }
}

struct FormNoticeBanner: View {
    var tone: DesignStatusTone = .danger
    let message: String
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        NoticeBanner(tone: tone, message: message, actionTitle: actionTitle, onAction: onAction)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
    }
}

struct FormNoticeSection: View {
    var tone: DesignStatusTone = .danger
    let message: String?
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        if let message {
            Section {
                FormNoticeBanner(tone: tone, message: message, actionTitle: actionTitle, onAction: onAction)
            }
        }
    }
}
