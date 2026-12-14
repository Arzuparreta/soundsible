import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct PlayOnDeviceSelection: Identifiable {
    let id = UUID()
    let owner: String
    let track: RemotePlaybackTrack
}

struct PlayOnDeviceAction: View {
    @Environment(AppModel.self) private var model
    let item: CarItem
    @Binding var selection: PlayOnDeviceSelection?

    var body: some View {
        if let owner = model.remotePlaybackOwner,
           let track = RemotePlaybackTrack(item: item, collection: model.collection) {
            Button {
                selection = PlayOnDeviceSelection(owner: owner, track: track)
            } label: {
                Label(StationMessages.main("trackActions.playOnDevice"), systemImage: "hifispeaker.and.homepod")
            }
        }
    }
}

extension View {
    func playOnDevicePicker(_ selection: Binding<PlayOnDeviceSelection?>) -> some View {
        sheet(item: selection) { choice in
            PlayOnDevicePicker(selection: choice)
        }
    }
}

struct ConnectSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var busy = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section {
                        NoticeBanner(tone: .danger, message: errorMessage)
                    }
                }

                Section {
                    thisDeviceRow
                } header: {
                    Text(StationMessages.shell("settings.group.thisDevice"))
                }

                Section {
                    let others = player.remoteControl.devices.filter { $0.deviceId != DeviceIdentity.id }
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
                        Task { await player.refreshRemoteDevices() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(StationMessages.shell("common.reload"))
                }
            }
            .task {
                await player.refreshRemoteDevices()
            }
            .presentationDragIndicator(.visible)
        }
    }

    private var thisDeviceRow: some View {
        let isLocalTarget = player.remoteControl.target == .local
        return Button {
            Task {
                await player.selectRemoteTarget(.local)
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
        let isSelected = player.remoteControl.target == .remote(device.deviceId)
        let isOnline = device.online || device.socketActive
        let isRemoteControlled = (device.protocol ?? 0) >= 1 && !device.commands.isEmpty

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                guard isOnline && isRemoteControlled else { return }
                Task {
                    await player.selectRemoteTarget(.remote(device.deviceId))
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
                                await player.transferHere(from: device.deviceId)
                                dismiss()
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                    }
                    if player.current != nil {
                        Button(StationMessages.shell("deviceSheet.moveHere")) {
                            performTransfer {
                                await player.transferTo(device.deviceId)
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
        errorMessage = nil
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

private struct PlayOnDevicePicker: View {
    private enum PickerPhase {
        case loading
        case loadFailed
        case devices([PlaybackDevice])
        case sending(String)
        case result(String, applied: Bool)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let selection: PlayOnDeviceSelection

    @State private var state: PickerPhase = .loading
    @State private var reload = UUID()
    @State private var target: PlaybackDevice?

    var body: some View {
        NavigationStack {
            List {
                switch state {
                case .loading:
                    ProgressView(StationMessages.shell("common.loading"))
                case .loadFailed:
                    Text(StationMessages.shell("common.loadFailed"))
                    retryButton
                case let .devices(devices):
                    if devices.isEmpty {
                        Text(StationMessages.shell("deviceSheet.emptyOthers"))
                    } else {
                        ForEach(devices) { device in
                            deviceRow(device)
                        }
                    }
                    retryButton
                case let .sending(device):
                    ProgressView(message("sendingTo", device: device))
                case let .result(text, applied):
                    Label(text, systemImage: applied ? "checkmark.circle" : "exclamationmark.circle")
                    if !applied { retryButton }
                }
            }
            .navigationTitle(StationMessages.shell("deviceSheet.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(StationMessages.shell("common.close")) { dismiss() }
                }
            }
        }
        .task(id: reload) { await load() }
        .task(id: target?.id) {
            if let target { await send(to: target) }
        }
        .onChange(of: model.remotePlaybackOwner, initial: true) { _, owner in
            if owner != selection.owner { dismiss() }
        }
        .interactiveDismissDisabled(target != nil)
    }

    private var retryButton: some View {
        Button(StationMessages.shell("common.retry")) {
            reload = UUID()
        }
    }

    private func deviceRow(_ device: PlaybackDevice) -> some View {
        Button {
            target = device
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(label(for: device))
                if let reason = device.unavailableReason {
                    Text(message(reasonKey(reason), device: label(for: device)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .disabled(device.unavailableReason != nil)
    }

    private func load() async {
        state = .loading
        do {
            let devices = try await model.remotePlaybackDevices(owner: selection.owner)
            state = .devices(devices)
        } catch {
            state = .loadFailed
        }
    }

    private func send(to device: PlaybackDevice) async {
        let name = label(for: device)
        state = .sending(name)
        do {
            let answer = try await model.playRemotely(selection.track, on: device, owner: selection.owner)
            let applied = answer.status == .applied
            let text = applied
                ? message("playingOnDevice", device: name)
                : message(reasonKey(answer.reason ?? "failed"), device: name)
            state = .result(text, applied: applied)
        } catch {
            state = .result(message("failed", device: name), applied: false)
        }
        target = nil
    }

    private func label(for device: PlaybackDevice) -> String {
        device.name ?? StationMessages.shell("deviceSheet.fallbackDevice")
    }

    private func reasonKey(_ reason: String) -> String {
        switch reason {
        case "offline", "unreachable": "offline"
        case "update_required": "updateRequired"
        case "unsupported": "unsupported"
        case "locked": "locked"
        case "needs_gesture": "needsGesture"
        case "timeout": "timeout"
        case "not_found": "notFound"
        case "nothing_playing": "nothingPlaying"
        default: "failed"
        }
    }

    private func message(_ key: String, device: String) -> String {
        StationMessages.text(Message(catalogue: "shell", key: "deviceSheet.\(key)", params: ["device": device]))
    }
}
