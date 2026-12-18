import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct ConnectSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var busy = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    thisDeviceRow
                } header: {
                    Text(StationMessages.shell("settings.group.thisDevice"))
                }

                Section {
                    let others = player.remote.control.devices.filter { $0.deviceId != DeviceIdentity.id }
                    if others.isEmpty {
                        Text(StationMessages.shell("deviceSheet.emptyOthers"))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(others, id: \.deviceId) { device in
                            remoteDeviceRow(device)
                        }
                    }
                } header: {
                    Text(StationMessages.shell("deviceSheet.title"))
                }
            }
            .navigationTitle(StationMessages.shell("deviceSheet.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(StationMessages.native("common.done")) { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await player.remote.refreshDevices() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(StationMessages.shell("common.reload"))
                }
            }
            .task {
                await player.remote.refreshDevices()
            }
            .presentationDragIndicator(.visible)
        }
    }

    private var thisDeviceRow: some View {
        let isLocalTarget = player.remote.control.target == .local
        return Button {
            Task {
                await player.remote.select(.local)
                dismiss()
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone")
                    .font(.title3)
                    .foregroundStyle(isLocalTarget ? Color.accentColor : .secondary)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(DeviceIdentity.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    if let current = player.current {
                        Text("\(current.title) · \(current.artist)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(StationMessages.shell("deviceSheet.useThisDevice"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isLocalTarget {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func remoteDeviceRow(_ device: Device) -> some View {
        let isSelected = player.remote.control.target == .remote(device.deviceId)
        let isOnline = device.online || device.socketActive
        let isRemoteControlled = (device.protocol ?? 0) >= 1 && !device.commands.isEmpty

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                guard isOnline && isRemoteControlled else { return }
                Task {
                    await player.remote.select(.remote(device.deviceId))
                    dismiss()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: symbol(for: device))
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : (isOnline ? .primary : .secondary))
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        let deviceLabel = device.deviceName.isEmpty
                            ? StationMessages.shell("deviceSheet.fallbackDevice")
                            : device.deviceName
                        Text(deviceLabel)
                            .font(.body.weight(.medium))
                            .foregroundStyle(isOnline ? .primary : .secondary)
                        if let playing = device.playing {
                            Text("\(playing.track.title ?? "") · \(playing.track.artist ?? "")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else if !isOnline {
                            Text(StationMessages.shell("deviceSheet.offline", params: ["device": deviceLabel]))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if !isRemoteControlled {
                            Text(StationMessages.shell("deviceSheet.unsupported", params: ["device": deviceLabel]))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    if isSelected {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(!isOnline || !isRemoteControlled)

            if isOnline && isRemoteControlled {
                HStack(spacing: 10) {
                    if device.playing != nil {
                        Button(StationMessages.native("connect.transferTo")) {
                            performTransfer {
                                await player.remote.transferHere(from: device.deviceId)
                                dismiss()
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                    }
                    if player.current != nil {
                        Button(StationMessages.shell("deviceSheet.moveHere")) {
                            performTransfer {
                                await player.remote.transfer(to: device.deviceId)
                                dismiss()
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                    }
                }
                .disabled(busy)
            }
        }
        .padding(.vertical, 4)
    }

    private func performTransfer(_ op: @escaping @MainActor () async -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            await op()
        }
    }

    private func symbol(for device: Device) -> String {
        if device.formFactor == .tv { return "tv" }
        switch device.deviceType {
        case .desktop: return "desktopcomputer"
        case .ios: return device.formFactor == .tablet ? "ipad" : "iphone"
        case .android: return device.formFactor == .tablet ? "apps.ipad" : "smartphone"
        case .car: return "car.fill"
        case .mobile: return device.formFactor == .tablet ? "ipad" : "iphone"
        case .web, .agent, .unknown: return "globe"
        }
    }
}
