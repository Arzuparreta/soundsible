import SoundsibleContract
import SoundsibleCore
import SwiftUI

struct PairedDevicesView: View {
    let owner: String

    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    @State private var devices: [PairedDeviceSummary]?
    @State private var selectedDevice: PairedDeviceSummary?
    @State private var confirmRevocation = false
    @State private var loading = true
    @State private var loadFailed = false
    @State private var revokeFailed = false
    @State private var revoking = false

    var body: some View {
        List {
            if loading || revoking {
                ProgressView(StationMessages.shell("common.loading"))
            }
            if loadFailed {
                Text(StationMessages.shell("common.loadFailed")).foregroundStyle(.secondary)
                Button(StationMessages.shell("common.retry")) { Task { await load() } }
                    .disabled(loading || revoking)
            }
            if revokeFailed {
                Text(StationMessages.shell("pairDevice.revokeFailed")).foregroundStyle(.secondary)
            }
            if let devices {
                if devices.isEmpty && !loading && !loadFailed {
                    Text(StationMessages.shell("pairDevice.empty")).foregroundStyle(.secondary)
                }
                ForEach(devices, id: \.ref) { device in
                    VStack(alignment: .leading) {
                        Text(name(of: device))
                        Text(details(for: device))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button(StationMessages.shell("pairDevice.revoke"), role: .destructive) {
                            selectedDevice = device
                            confirmRevocation = true
                        }
                        .buttonStyle(.borderless)
                        .disabled(loading || revoking || loadFailed)
                    }
                }
            }
        }
        .navigationTitle(StationMessages.shell("settings.pairedDevices"))
        .task { await load() }
        .refreshable {
            if !loading && !revoking { await load() }
        }
        .confirmationDialog(
            StationMessages.shell("pairDevice.revokeTitle"),
            isPresented: $confirmRevocation,
            titleVisibility: .visible,
            presenting: selectedDevice
        ) { device in
            Button(StationMessages.shell("pairDevice.revokeConfirm"), role: .destructive) {
                Task { await revoke(device) }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: { device in
            Text(StationMessages.text(Message(
                catalogue: "shell", key: "pairDevice.revokeMsg", params: ["name": name(of: device)]
            )))
        }
    }

    private func name(of device: PairedDeviceSummary) -> String {
        device.name ?? StationMessages.shell("pairDevice.pairedFallback")
    }

    private func details(for device: PairedDeviceSummary) -> String {
        let type = device.isCurrent ? StationMessages.shell("settings.group.thisDevice")
            : device.deviceType ?? StationMessages.shell("pairDevice.phoneType")
        let when = device.lastUsedAt.flatMap(Self.stationDate.date(from:))?.formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)
        ) ?? StationMessages.shell("pairDevice.never")
        let lastUsed = StationMessages.text(Message(
            catalogue: "shell", key: "pairDevice.lastUsed", params: ["when": when]
        ))
        return "\(type) · \(lastUsed)"
    }

    private static let stationDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private func load() async {
        loading = true
        loadFailed = false
        defer { loading = false }
        do {
            devices = try await model.readPairedDevices(owner: owner)
        } catch is CancellationError {
            return
        } catch {
            loadFailed = true
        }
    }

    private func revoke(_ device: PairedDeviceSummary) async {
        guard !loading, !revoking, !loadFailed else { return }
        revoking = true
        revokeFailed = false
        defer { revoking = false }
        do {
            try await model.revokePairedDevice(device, owner: owner)
            guard model.pairedDevicesOwner == owner else { return }
            devices?.removeAll { $0.ref == device.ref }
            await load()
        } catch is CancellationError {
            return
        } catch {
            revokeFailed = true
        }
    }
}
