import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct DevicesSettingsView: View {
    private let fixture: [PairedDeviceSummary]?

    /// `fixture` stands in for the station's paired devices (previews and snapshots).
    init(fixture: [PairedDeviceSummary]? = nil) {
        self.fixture = fixture
    }

    var body: some View {
        ScreenHost(make: { [fixture] in DevicesSettingsModel(fixture: fixture) }) {
            DevicesSettingsContent(screen: $0)
        }
    }
}

private struct DevicesSettingsContent: View {
    @Environment(AppModel.self) private var app
    @Environment(\.locale) private var locale

    let screen: DevicesSettingsModel

    var body: some View {
        @Bindable var form = screen
        List {
            thisDeviceSection(form: screen)

            if let owner = app.session.pairedDevicesScope {
                pairedDevicesSection(owner: owner)
                    .id("paired-\(owner)")
            }

            if app.session.canWriteLibrary {
                DevicesPairingSection(screen: screen)
                DevicesTvApprovalSection(screen: screen)
            }
        }
        .settingsScreen(StationMessages.shell("settings.devices"))
        .onAppear { screen.bind(app) }
        .onDisappear { screen.saveDeviceName() }
        .task(id: app.session.pairedDevicesScope) {
            screen.bind(app)
            if let owner = app.session.pairedDevicesScope {
                await screen.loadPairedDevices(owner: owner)
            }
        }
        .task {
            screen.bind(app)
            await screen.loadPairingSessions()
        }
        .refreshable { await screen.refreshAll() }
        .sheet(isPresented: .isPresent($form.activeQrSession)) {
            if let session = screen.activeQrSession {
                PairingQRCodeSheet(session: session) {
                    screen.activeQrSession = nil
                }
            }
        }
        .confirmationDialog(
            StationMessages.shell("pairDevice.revokeTitle"),
            isPresented: .isPresent($form.revocationTarget),
            titleVisibility: .visible,
            presenting: screen.revocationTarget
        ) { device in
            Button(StationMessages.shell("pairDevice.revokeConfirm"), role: .destructive) {
                if let owner = app.session.pairedDevicesScope {
                    Task { await screen.revoke(device, owner: owner) }
                }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: { device in
            Text(StationMessages.shell(
                "pairDevice.revokeMsg",
                params: ["name": device.name ?? StationMessages.shell("pairDevice.pairedFallback")]
            ))
        }
    }

    private func thisDeviceSection(form: DevicesSettingsModel) -> some View {
        @Bindable var form = form
        return SettingsSection(
            StationMessages.shell("settings.group.thisDevice"),
            footer: StationMessages.shell("settings.note.device")
        ) {
            SettingsFieldRow(placeholder: StationMessages.shell("settings.deviceName"), text: $form.deviceName)
                .onSubmit { screen.saveDeviceName() }
            if let connection = app.session.pairedConnection {
                SettingsValueRow(
                    StationMessages.shell("settings.connection"),
                    value: connection.baseURL.host ?? connection.baseURL.absoluteString
                )
            }
        }
    }

    private func pairedDevicesSection(owner: AccountScope) -> some View {
        SettingsSection(StationMessages.shell("settings.pairedDevices")) {
            if screen.loadingDevices {
                SettingsLoadingRow()
            }
            if screen.devicesFailed {
                SettingsRetryRow(message: StationMessages.shell("common.loadFailed")) {
                    Task { await screen.loadPairedDevices(owner: owner) }
                }
            }
            if screen.revokeFailed {
                FormNoticeBanner(tone: .danger, message: StationMessages.shell("pairDevice.revokeFailed"))
            }
            if let pairedDevices = screen.pairedDevices {
                if pairedDevices.isEmpty && !screen.loadingDevices && !screen.devicesFailed {
                    SettingsCaptionRow(StationMessages.shell("pairDevice.empty"))
                }
                ForEach(pairedDevices, id: \.ref) { device in
                    pairedDeviceRow(device)
                }
            }
        }
    }

    private func pairedDeviceRow(_ device: PairedDeviceSummary) -> some View {
        SettingsRow(
            device.name ?? StationMessages.shell("pairDevice.pairedFallback"),
            subtitle: deviceDetails(for: device),
            icon: .device
        ) {
            if device.isCurrent {
                StatusTag(StationMessages.shell("settings.group.thisDevice"), tone: .accent)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(StationMessages.shell("pairDevice.revoke"), role: .destructive) {
                screen.revocationTarget = device
            }
            .disabled(screen.loadingDevices || screen.devicesFailed)
        }
        .contextMenu {
            Button(StationMessages.shell("pairDevice.revoke"), role: .destructive) {
                screen.revocationTarget = device
            }
            .disabled(screen.loadingDevices || screen.devicesFailed)
        }
    }

    private func deviceDetails(for device: PairedDeviceSummary) -> String {
        let type = device.deviceType ?? StationMessages.shell("pairDevice.phoneType")
        let when = CardDateFormatter.parse(device.lastUsedAt)?.formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)
        ) ?? StationMessages.shell("pairDevice.never")
        let used = StationMessages.shell("pairDevice.lastUsed", params: ["when": when])
        return "\(type) · \(used)"
    }
}
