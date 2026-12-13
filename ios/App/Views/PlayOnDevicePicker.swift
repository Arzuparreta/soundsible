import SoundsibleContract
import SoundsibleCore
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

    init(selection: PlayOnDeviceSelection) {
        self.selection = selection
    }

    var body: some View {
        NavigationStack {
            List {
                switch state {
                case .loading:
                    ProgressView(StationMessages.shell("common.loading"))
                case .loadFailed:
                    Text(StationMessages.shell("common.loadFailed"))
                    retryButton
                case .devices(let devices):
                    if devices.isEmpty {
                        Text(StationMessages.shell("deviceSheet.emptyOthers"))
                    } else {
                        ForEach(devices) { device in
                            deviceRow(device)
                        }
                    }
                    retryButton
                case .sending(let device):
                    ProgressView(message("sendingTo", device: device))
                case .result(let text, let applied):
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
            state = .loading
            reload = UUID()
        }
    }

    private func deviceRow(_ device: PlaybackDevice) -> some View {
        Button {
            guard target == nil else { return }
            state = .sending(name(of: device))
            target = device
        } label: {
            Label {
                VStack(alignment: .leading) {
                    Text(name(of: device))
                    if let reason = device.unavailableReason {
                        Text(failure(reason, device: name(of: device)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: icon(for: device))
            }
        }
        .disabled(device.unavailableReason != nil)
    }

    private func name(of device: PlaybackDevice) -> String {
        device.name ?? StationMessages.shell("deviceSheet.fallbackDevice")
    }

    private func icon(for device: PlaybackDevice) -> String {
        switch device.formFactor ?? device.type {
        case "phone", "ios", "android": "iphone"
        case "tablet": "ipad"
        case "car": "car"
        case "tv": "tv"
        default: "desktopcomputer"
        }
    }

    private func load() async {
        do {
            let devices = try await model.remotePlaybackDevices(owner: selection.owner)
            guard !Task.isCancelled else { return }
            state = .devices(devices)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, model.remotePlaybackOwner == selection.owner else { return }
            state = .loadFailed
        }
    }

    private func send(to device: PlaybackDevice) async {
        let name = name(of: device)
        defer { target = nil }
        do {
            let answer = try await model.playRemotely(selection.track, on: device, owner: selection.owner)
            guard !Task.isCancelled else { return }
            if answer.status == .applied {
                state = .result(message("playingOnDevice", device: name), applied: true)
            } else {
                state = .result(failure(answer.reason, device: name), applied: false)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, model.remotePlaybackOwner == selection.owner else { return }
            state = .result(failure(nil, device: name), applied: false)
        }
    }

    private func failure(_ reason: String?, device: String) -> String {
        let key = switch reason {
        case "offline": "offline"
        case "timeout": "timeout"
        case "update_required": "updateRequired"
        case "unsupported": "unsupported"
        case "locked": "locked"
        case "not_found": "notFound"
        case "needs_gesture": "needsGesture"
        case "nothing_playing": "nothingPlaying"
        default: "failed"
        }
        return message(key, device: device)
    }

    private func message(_ key: String, device: String) -> String {
        StationMessages.text(Message(catalogue: "shell", key: "deviceSheet.\(key)", params: ["device": device]))
    }
}
