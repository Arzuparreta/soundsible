import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct PlayOnDeviceSelection: Identifiable {
    let id = UUID()
    let owner: AccountScope
    let track: RemotePlaybackTrack
}

struct PlayOnDeviceAction: View {
    @Environment(AppModel.self) private var model
    let item: PlayableItem
    @Binding var selection: PlayOnDeviceSelection?

    var body: some View {
        if let owner = model.playOnDevice.scope,
           let track = RemotePlaybackTrack(item: item, collection: model.collectionStore.collection) {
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
        .onChange(of: model.playOnDevice.scope, initial: true) { _, owner in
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
            let devices = try await model.playOnDevice.devices(in: selection.owner)
            state = .devices(devices)
        } catch {
            state = .loadFailed
        }
    }

    private func send(to device: PlaybackDevice) async {
        let name = label(for: device)
        state = .sending(name)
        do {
            let answer = try await model.playOnDevice.play(selection.track, on: device, in: selection.owner)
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
        StationMessages.shell("deviceSheet.\(key)", params: ["device": device])
    }
}
