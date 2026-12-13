import CoreImage.CIFilterBuiltins
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

struct DevicesSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(StationSettingsStore.self) private var stationSettings
    @Environment(\.locale) private var locale

    @State private var deviceName = DeviceIdentity.name
    @State private var pairedDevices: [PairedDeviceSummary]?
    @State private var selectedDevice: PairedDeviceSummary?
    @State private var confirmRevocation = false
    @State private var loadingDevices = false
    @State private var devicesFailed = false
    @State private var revokeFailed = false

    @State private var sessionsError: String?
    @State private var autoConfirmSession = true
    @State private var busySession = false
    @State private var activeQrSession: StationPairingSession?

    @State private var tvCode = ""
    @State private var tvLookup: TvAuthLookupResponse?
    @State private var tvResultMessage: String?
    @State private var tvError: String?
    @State private var tvBusy = false

    var body: some View {
        Form {
            thisDeviceSection

            if let owner = model.pairedDevicesOwner {
                pairedDevicesSection(owner: owner)
                    .id("paired-\(owner)")
            }

            if model.canWriteLibrary {
                pairingSessionsSection
                tvApprovalSection
            }
        }
        .navigationTitle(StationMessages.shell("settings.devices"))
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear(perform: saveDeviceName)
        .task(id: model.pairedDevicesOwner) {
            if let owner = model.pairedDevicesOwner {
                await loadPairedDevices(owner: owner)
            }
        }
        .task {
            await loadPairingSessions()
        }
        .refreshable {
            if let owner = model.pairedDevicesOwner {
                await loadPairedDevices(owner: owner)
            }
            await loadPairingSessions()
        }
        .sheet(item: Binding(
            get: { activeQrSession.map { IdentifiableSession(session: $0) } },
            set: { wrapper in activeQrSession = wrapper?.session }
        )) { wrapper in
            PairingQRCodeSheet(session: wrapper.session) {
                activeQrSession = nil
            }
        }
        .confirmationDialog(
            StationMessages.shell("pairDevice.revokeTitle"),
            isPresented: $confirmRevocation,
            titleVisibility: .visible,
            presenting: selectedDevice
        ) { device in
            Button(StationMessages.shell("pairDevice.revokeConfirm"), role: .destructive) {
                if let owner = model.pairedDevicesOwner {
                    Task { await revoke(device, owner: owner) }
                }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: { device in
            Text(StationMessages.text(Message(
                catalogue: "shell",
                key: "pairDevice.revokeMsg",
                params: ["name": device.name ?? StationMessages.shell("pairDevice.pairedFallback")]
            )))
        }
    }

    private var thisDeviceSection: some View {
        Section {
            TextField(StationMessages.shell("settings.deviceName"), text: $deviceName)
                .onSubmit(saveDeviceName)
            if case let .paired(connection) = model.phase {
                LabeledContent(StationMessages.shell("settings.connection")) {
                    Text(connection.baseURL.host ?? connection.baseURL.absoluteString)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(StationMessages.shell("settings.group.thisDevice"))
        } footer: {
            Text(StationMessages.shell("settings.note.device"))
        }
    }

    @ViewBuilder
    private func pairedDevicesSection(owner: String) -> some View {
        Section {
            if loadingDevices {
                ProgressView(StationMessages.shell("common.loading"))
            }
            if devicesFailed {
                Text(StationMessages.shell("common.loadFailed"))
                    .foregroundStyle(.secondary)
                Button(StationMessages.shell("common.retry")) {
                    Task { await loadPairedDevices(owner: owner) }
                }
            }
            if revokeFailed {
                NoticeBanner(tone: .danger, message: StationMessages.shell("pairDevice.revokeFailed"))
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            if let pairedDevices {
                if pairedDevices.isEmpty && !loadingDevices && !devicesFailed {
                    Text(StationMessages.shell("pairDevice.empty"))
                        .foregroundStyle(.secondary)
                }
                ForEach(pairedDevices, id: \.ref) { device in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(device.name ?? StationMessages.shell("pairDevice.pairedFallback"))
                                .font(.body.weight(.medium))
                            Spacer()
                            if device.isCurrent {
                                StatusTag(StationMessages.shell("settings.group.thisDevice"), tone: .accent)
                            }
                        }
                        Text(deviceDetails(for: device))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button(StationMessages.shell("pairDevice.revoke"), role: .destructive) {
                            selectedDevice = device
                            confirmRevocation = true
                        }
                        .font(.subheadline)
                        .buttonStyle(.borderless)
                        .disabled(loadingDevices || devicesFailed)
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text(StationMessages.shell("settings.pairedDevices"))
        }
    }

    private var pairingSessionsSection: some View {
        Section {
            Toggle(StationMessages.native("devices.autoConfirm"), isOn: $autoConfirmSession)
            Button(StationMessages.native("devices.createSession")) {
                Task { await createPairingSession() }
            }
            .disabled(busySession)

            if let sessionsError {
                NoticeBanner(tone: .warning, message: sessionsError)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            ForEach(stationSettings.pairingSessions, id: \.sessionId) { session in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(session.code)
                            .font(.headline.monospaced())
                            .textSelection(.enabled)
                        Spacer()
                        StatusTag(session.status, tone: session.status == "claimed" ? .warning : .neutral)
                    }
                    if let name = session.deviceName, !name.isEmpty {
                        Text(name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 12) {
                        Button(StationMessages.shell("pairDevice.copy")) {
                            UIPasteboard.general.string = session.code
                        }
                        .buttonStyle(.borderless)

                        if session.connect?.qrText != nil {
                            Button(StationMessages.native("auth.scanQR")) {
                                activeQrSession = session
                            }
                            .buttonStyle(.borderless)
                        }

                        if session.status == "claimed" {
                            Button(StationMessages.main("tvApprove.approve")) {
                                Task { await confirmSession(session) }
                            }
                            .buttonStyle(.borderless)
                        }

                        if session.status == "pending" || session.status == "claimed" {
                            Button(StationMessages.shell("pairDevice.cancel"), role: .destructive) {
                                Task { await cancelSession(session) }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .font(.subheadline)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text(StationMessages.shell("pairDevice.pairNew"))
        } footer: {
            Text(StationMessages.shell("settings.pairNote"))
        }
    }

    private var tvApprovalSection: some View {
        Section {
            TextField(StationMessages.main("tvApprove.codePlaceholder"), text: $tvCode)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            Button(tvBusy ? StationMessages.main("tvApprove.lookingUp") : StationMessages.main("tvApprove.lookup")) {
                Task { await lookupTv() }
            }
            .disabled(tvBusy || tvCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if let tvLookup {
                VStack(alignment: .leading, spacing: 6) {
                    Text(tvLookup.deviceName).font(.headline)
                    HStack(spacing: 16) {
                        Button(StationMessages.main("tvApprove.approve")) {
                            Task { await decideTv(approve: true) }
                        }
                        .buttonStyle(.borderedProminent)
                        Button(StationMessages.main("tvApprove.deny"), role: .destructive) {
                            Task { await decideTv(approve: false) }
                        }
                        .buttonStyle(.bordered)
                    }
                    .disabled(tvBusy)
                }
            }

            if let tvResultMessage {
                NoticeBanner(tone: .info, message: tvResultMessage)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            if let tvError {
                NoticeBanner(tone: .danger, message: tvError)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        } header: {
            Text(StationMessages.shell("settings.group.tv"))
        } footer: {
            Text(StationMessages.shell("settings.tvApproveHint"))
        }
    }

    private func saveDeviceName() {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != DeviceIdentity.name else { return }
        DeviceIdentity.name = trimmed
        player.announceDevice()
    }

    private func deviceDetails(for device: PairedDeviceSummary) -> String {
        let type = device.deviceType ?? StationMessages.shell("pairDevice.phoneType")
        let when = device.lastUsedAt.flatMap(Self.stationDate.date(from:))?.formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)
        ) ?? StationMessages.shell("pairDevice.never")
        let used = StationMessages.text(Message(catalogue: "shell", key: "pairDevice.lastUsed", params: ["when": when]))
        return "\(type) · \(used)"
    }

    private static let stationDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private func loadPairedDevices(owner: String) async {
        loadingDevices = true
        devicesFailed = false
        defer { loadingDevices = false }
        do {
            let loaded = try await model.readPairedDevices(owner: owner)
            guard model.pairedDevicesOwner == owner else { return }
            pairedDevices = loaded
        } catch is CancellationError {
            return
        } catch {
            guard model.pairedDevicesOwner == owner else { return }
            Log.network.error("Paired devices load failed: \(error.localizedDescription, privacy: .public)")
            devicesFailed = true
        }
    }

    private func revoke(_ device: PairedDeviceSummary, owner: String) async {
        revokeFailed = false
        do {
            try await model.revokePairedDevice(device, owner: owner)
            if case .paired = model.phase {
                await loadPairedDevices(owner: owner)
            }
        } catch is CancellationError {
            return
        } catch {
            guard model.pairedDevicesOwner == owner else { return }
            Log.network.error("Device revocation failed: \(error.localizedDescription, privacy: .public)")
            revokeFailed = true
        }
    }

    private func loadPairingSessions() async {
        guard case let .paired(station) = model.phase, model.canWriteLibrary else { return }
        do {
            try await stationSettings.refreshPairingSessions(using: model.client, station: station)
            sessionsError = nil
        } catch {
            Log.network.error("Pairing sessions load failed: \(error.localizedDescription, privacy: .public)")
            sessionsError = error.localizedDescription
        }
    }

    private func createPairingSession() async {
        guard case let .paired(station) = model.phase else { return }
        busySession = true
        defer { busySession = false }
        do {
            let created = try await model.client.createPairingSession(
                autoConfirm: autoConfirmSession,
                displayActive: true,
                using: station
            )
            await loadPairingSessions()
            activeQrSession = created
        } catch {
            Log.network.error("Create pairing session failed: \(error.localizedDescription, privacy: .public)")
            sessionsError = error.localizedDescription
        }
    }

    private func confirmSession(_ session: StationPairingSession) async {
        guard case let .paired(station) = model.phase else { return }
        busySession = true
        defer { busySession = false }
        do {
            _ = try await model.client.confirmPairingSession(sessionID: session.sessionId, using: station)
            await loadPairingSessions()
        } catch {
            Log.network.error("Confirm pairing session failed: \(error.localizedDescription, privacy: .public)")
            sessionsError = error.localizedDescription
        }
    }

    private func cancelSession(_ session: StationPairingSession) async {
        guard case let .paired(station) = model.phase else { return }
        busySession = true
        defer { busySession = false }
        do {
            _ = try await model.client.cancelPairingSession(sessionID: session.sessionId, using: station)
            await loadPairingSessions()
        } catch {
            Log.network.error("Cancel pairing session failed: \(error.localizedDescription, privacy: .public)")
            sessionsError = error.localizedDescription
        }
    }

    private func lookupTv() async {
        guard case let .paired(station) = model.phase else { return }
        tvBusy = true
        tvError = nil
        tvResultMessage = nil
        defer { tvBusy = false }
        do {
            tvLookup = try await model.client.tvAuthLookup(
                code: tvCode.trimmingCharacters(in: .whitespacesAndNewlines),
                using: station
            )
        } catch {
            Log.network.error("TV auth lookup failed: \(error.localizedDescription, privacy: .public)")
            tvLookup = nil
            tvError = error.localizedDescription
        }
    }

    private func decideTv(approve: Bool) async {
        guard case let .paired(station) = model.phase, let lookup = tvLookup else { return }
        tvBusy = true
        tvError = nil
        defer { tvBusy = false }
        do {
            if approve {
                let res = try await model.client.tvAuthApprove(code: lookup.code, using: station)
                let accountName = model.stationAccount?.displayName ?? model.stationAccount?.username ?? ""
                tvResultMessage = StationMessages.main(
                    "tvApprove.approvedBody",
                    params: ["device": res.deviceName ?? lookup.deviceName, "name": accountName]
                )
            } else {
                _ = try await model.client.tvAuthDeny(code: lookup.code, using: station)
                tvResultMessage = StationMessages.main("tvApprove.deniedBody")
            }
            tvLookup = nil
            tvCode = ""
        } catch {
            Log.network.error("TV decision failed: \(error.localizedDescription, privacy: .public)")
            tvError = error.localizedDescription
        }
    }
}

private struct IdentifiableSession: Identifiable {
    let session: StationPairingSession
    var id: String { session.sessionId }
}

private struct PairingQRCodeSheet: View {
    let session: StationPairingSession
    let onDone: () -> Void

    private let context = CIContext()

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text(StationMessages.shell("pairDevice.pairTitle"))
                    .font(.title2.bold())
                if let qrText = session.connect?.qrText ?? session.connect?.playerUrl,
                   let image = renderQR(qrText) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 220, height: 220)
                        .padding()
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                Text(session.code)
                    .font(.title3.monospaced().bold())
                    .textSelection(.enabled)
                Button(StationMessages.shell("pairDevice.copy")) {
                    UIPasteboard.general.string = session.code
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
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
