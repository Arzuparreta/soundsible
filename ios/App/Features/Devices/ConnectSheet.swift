import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// Where playback happens: this device, or another one on the station.
struct ConnectSheet: View {
    var body: some View {
        ScreenHost(make: ConnectSheetModel.init) { ConnectSheetContent(screen: $0) }
    }
}

private struct ConnectSheetContent: View {
    @Environment(AppModel.self) private var app
    @Environment(PlaybackController.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    let screen: ConnectSheetModel

    var body: some View {
        NavigationStack {
            List {
                SettingsSection(StationMessages.shell("settings.group.thisDevice")) {
                    thisDeviceRow
                }

                SettingsSection(StationMessages.shell("deviceSheet.title")) {
                    let others = player.remote.control.devices.filter { $0.deviceId != DeviceIdentity.id }
                    if others.isEmpty {
                        SettingsCaptionRow(StationMessages.shell("deviceSheet.emptyOthers"))
                    } else {
                        ForEach(others, id: \.deviceId) { device in
                            remoteDeviceRow(device)
                        }
                    }
                }
            }
            .settingsScreen(StationMessages.shell("deviceSheet.title"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(StationMessages.native("common.done")) { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await screen.refreshDevices() }
                    } label: {
                        IconView(.refresh)
                    }
                    .accessibilityLabel(StationMessages.shell("common.reload"))
                }
            }
            .task {
                screen.bind(app)
                await screen.refreshDevices()
            }
            .presentationDragIndicator(.visible)
        }
    }

    private func deviceLabel(_ title: String, _ detail: String?, online: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).themedFont(.title, weight: .medium, ink: online ? .primary : .secondary)
            if let detail {
                Text(detail).themedFont(.caption, ink: .secondary).lineLimit(1)
            }
        }
    }

    private var thisDeviceRow: some View {
        let isLocalTarget = player.remote.control.target == .local
        return Button {
            Task {
                await screen.select(.local)
                dismiss()
            }
        } label: {
            HStack(spacing: theme.density.spaceMd) {
                IconView(.device, size: theme.density.iconMd)
                    .foregroundStyle(isLocalTarget ? theme.accent.swiftUIColor : theme.palette.inkSecondary.swiftUIColor)
                    .frame(width: theme.density.iconLg)
                deviceLabel(
                    DeviceIdentity.name,
                    player.current.map { "\($0.title) · \($0.artist)" } ?? StationMessages.shell("deviceSheet.useThisDevice")
                )
                Spacer()
                if isLocalTarget {
                    IconView(.check, size: theme.density.iconMd)
                        .foregroundStyle(theme.accent.swiftUIColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsRowChrome()
    }

    private func remoteDeviceRow(_ device: Device) -> some View {
        let isSelected = player.remote.control.target == .remote(device.deviceId)
        let isOnline = device.online || device.socketActive
        let isRemoteControlled = (device.protocol ?? 0) >= 1 && !device.commands.isEmpty
        let label = device.deviceName.isEmpty ? StationMessages.shell("deviceSheet.fallbackDevice") : device.deviceName
        let detail: String? = if let playing = device.playing {
            "\(playing.track.title ?? "") · \(playing.track.artist ?? "")"
        } else if !isOnline {
            StationMessages.shell("deviceSheet.offline", params: ["device": label])
        } else if !isRemoteControlled {
            StationMessages.shell("deviceSheet.unsupported", params: ["device": label])
        } else {
            nil
        }

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                guard isOnline && isRemoteControlled else { return }
                Task {
                    await screen.select(.remote(device.deviceId))
                    dismiss()
                }
            } label: {
                HStack(spacing: theme.density.spaceMd) {
                    IconView(.outputDevice, size: theme.density.iconMd)
                        .foregroundStyle(isSelected ? theme.accent.swiftUIColor : theme.palette.inkSecondary.swiftUIColor)
                        .frame(width: theme.density.iconLg)
                    deviceLabel(label, detail, online: isOnline)
                    Spacer()
                    if isSelected {
                        IconView(.check, size: theme.density.iconMd)
                            .foregroundStyle(theme.accent.swiftUIColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isOnline || !isRemoteControlled)

            if isOnline && isRemoteControlled {
                HStack(spacing: 10) {
                    if device.playing != nil {
                        Button(StationMessages.native("connect.transferTo")) {
                            Task {
                                await screen.transferHere(from: device.deviceId)
                                dismiss()
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                    if player.current != nil {
                        Button(StationMessages.shell("deviceSheet.moveHere")) {
                            Task {
                                await screen.transfer(to: device.deviceId)
                                dismiss()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .themedFont(.caption, weight: .semibold)
                .disabled(screen.isTransferring)
            }
        }
        .padding(.vertical, 4)
        .settingsRowChrome()
    }
}
