import CoreImage.CIFilterBuiltins
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

/// Pairing a new phone or browser: sessions that show a code or a QR.
struct DevicesPairingSection: View {
    let screen: DevicesSettingsModel
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var form = screen
        SettingsSection(StationMessages.shell("pairDevice.pairNew"), footer: StationMessages.shell("settings.pairNote")) {
            SettingsToggleRow(StationMessages.native("devices.autoConfirm"), isOn: $form.autoConfirmSession)
            SettingsActionRow(StationMessages.native("devices.createSession")) {
                Task { await screen.createPairingSession() }
            }
            .disabled(screen.sessionsRunner.isWorking)

            if let sessionsError = screen.sessionsRunner.errorMessage {
                FormNoticeBanner(tone: .warning, message: sessionsError)
            }

            ForEach(app.stationSettings.pairingSessions, id: \.sessionId) { session in
                sessionRow(session)
            }
        }
    }

    private func sessionRow(_ session: StationPairingSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(session.code).themedFont(.title, weight: .semibold).monospaced().textSelection(.enabled)
                Spacer()
                StatusTag(session.status, tone: session.status == "claimed" ? .warning : .neutral)
            }
            if let name = session.deviceName, !name.isEmpty {
                Text(name).themedFont(.caption, ink: .secondary)
            }
            HStack(spacing: 12) {
                Button(StationMessages.shell("pairDevice.copy")) {
                    UIPasteboard.general.string = session.code
                }
                if session.connect?.qrText != nil {
                    Button(StationMessages.native("auth.scanQR")) {
                        screen.activeQrSession = session
                    }
                }
                if session.status == "claimed" {
                    Button(StationMessages.main("tvApprove.approve")) {
                        Task { await screen.confirmSession(session) }
                    }
                }
                if session.status == "pending" || session.status == "claimed" {
                    Button(StationMessages.shell("pairDevice.cancel"), role: .destructive) {
                        Task { await screen.cancelSession(session) }
                    }
                }
            }
            .themedFont(.label, ink: .accent)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
        .settingsRowChrome()
    }
}

/// Approving a TV that shows a code and asks to sign in as this account.
struct DevicesTvApprovalSection: View {
    let screen: DevicesSettingsModel

    var body: some View {
        @Bindable var form = screen
        SettingsSection(StationMessages.shell("settings.group.tv"), footer: StationMessages.shell("settings.tvApproveHint")) {
            SettingsFieldRow(placeholder: StationMessages.main("tvApprove.codePlaceholder"), text: $form.tvCode)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            SettingsActionRow(
                screen.tvRunner.isWorking ? StationMessages.main("tvApprove.lookingUp") : StationMessages.main("tvApprove.lookup")
            ) {
                Task { await screen.lookupTv() }
            }
            .disabled(!screen.canLookupTv)

            if let tvLookup = screen.tvLookup {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tvLookup.deviceName).themedFont(.title, weight: .semibold)
                    HStack(spacing: 16) {
                        Button(StationMessages.main("tvApprove.approve")) {
                            Task { await screen.decideTv(approve: true) }
                        }
                        .buttonStyle(.borderedProminent)
                        Button(StationMessages.main("tvApprove.deny"), role: .destructive) {
                            Task { await screen.decideTv(approve: false) }
                        }
                        .buttonStyle(.bordered)
                    }
                    .themedFont(.label, weight: .semibold)
                    .disabled(screen.tvRunner.isWorking)
                }
                .settingsRowChrome()
            }

            if let tvResultMessage = screen.tvResultMessage {
                FormNoticeBanner(tone: .info, message: tvResultMessage)
            }
            if let tvError = screen.tvRunner.errorMessage {
                FormNoticeBanner(tone: .danger, message: tvError)
            }
        }
    }
}

/// The QR code of a pairing session, to scan from the new device.
struct PairingQRCodeSheet: View {
    let session: StationPairingSession
    let onDone: () -> Void

    @Environment(\.theme) private var theme
    private let context = CIContext()

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text(StationMessages.shell("pairDevice.pairTitle")).themedFont(.h2)
                if let qrText = session.connect?.qrText ?? session.connect?.playerUrl,
                   let image = renderQR(qrText) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 220, height: 220)
                        .padding()
                        .background(Color.white, in: RoundedRectangle(cornerRadius: DesignTokens.radiusLg, style: .continuous))
                }
                Text(session.code).themedFont(.h3).monospaced().textSelection(.enabled)
                ActionButton(StationMessages.shell("pairDevice.copy"), tone: .primary) {
                    UIPasteboard.general.string = session.code
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .soundsibleCanvas()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(StationMessages.native("common.done"), action: onDone)
                }
            }
        }
    }

    private func renderQR(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cgImage = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
