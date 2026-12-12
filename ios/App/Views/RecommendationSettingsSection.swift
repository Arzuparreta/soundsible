import SoundsibleCore
import SwiftUI

struct RecommendationSettingsSection: View {
    let owner: String

    @Environment(AppModel.self) private var model
    @State private var learning: Bool?
    @State private var pendingLearning: Bool?
    @State private var loading = false
    @State private var loadAttempt = 0
    @State private var loadFailed = false
    @State private var writeFailed = false
    @State private var confirmReset = false
    @State private var resetDone = false
    @State private var pendingResetKey: UUID?

    private var disabled: Bool { loading || loadFailed || model.isSavingDiscoverySettings }

    var body: some View {
        Section {
            if let learning {
                Menu {
                    learningOption(true, selected: pendingLearning ?? learning)
                    learningOption(false, selected: pendingLearning ?? learning)
                } label: {
                    LabeledContent {
                        Text(pendingLearning ?? learning ? "On" : "Off")
                    } label: {
                        Text(StationMessages.shell("settings.learnActivity"))
                    }
                }
                .disabled(disabled)

                Button(StationMessages.shell("settings.resetLearning"), role: .destructive) {
                    confirmReset = true
                }
                .disabled(disabled)
            }
            if loading || model.isSavingDiscoverySettings {
                ProgressView()
            }
            if loadFailed {
                Text(StationMessages.shell("common.loadFailed"))
                    .foregroundStyle(.secondary)
                Button(StationMessages.shell("common.retry")) { loadAttempt += 1 }
            }
            if writeFailed {
                Text(StationMessages.shell("settings.toast.notSaved"))
                    .foregroundStyle(.secondary)
            }
            if resetDone {
                Text(StationMessages.main("settings.resetLearningDone"))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(StationMessages.shell("settings.group.recommendations"))
        } footer: {
            Text(StationMessages.shell("settings.learnActivityNote"))
        }
        .task(id: loadAttempt) { await load() }
        .onChange(of: model.discoveryRevision) {
            // A write can finish after Settings has been reopened.
            loadAttempt += 1
        }
        .confirmationDialog(
            StationMessages.shell("settings.resetLearning"),
            isPresented: $confirmReset,
            titleVisibility: .visible
        ) {
            Button(StationMessages.shell("settings.resetLearning"), role: .destructive) {
                updateLearning(nil)
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: {
            Text(StationMessages.shell("settings.resetLearningConfirm"))
        }
    }

    private func learningOption(_ enabled: Bool, selected: Bool) -> some View {
        Button {
            updateLearning(enabled)
        } label: {
            if selected == enabled {
                Label(enabled ? "On" : "Off", systemImage: "checkmark")
            } else {
                Text(enabled ? "On" : "Off")
            }
        }
    }

    private func load() async {
        guard model.discoverySettingsOwner == owner,
              case let .paired(station) = model.phase else { return }
        loading = true
        loadFailed = false
        defer { if !Task.isCancelled { loading = false } }
        do {
            let settings = try await model.client.discoverySettings(using: station)
            guard !Task.isCancelled, model.discoverySettingsOwner == owner else { return }
            learning = settings.learningEnabled
        } catch {
            guard !Task.isCancelled, model.discoverySettingsOwner == owner else { return }
            loadFailed = true
        }
    }

    private func updateLearning(_ enabled: Bool?) {
        guard !disabled, enabled == nil || enabled != learning else { return }
        let key = enabled == nil ? (pendingResetKey ?? UUID()) : UUID()
        if enabled == nil { pendingResetKey = key }
        pendingLearning = enabled
        writeFailed = false
        resetDone = false
        Task {
            defer { pendingLearning = nil }
            do {
                try await model.updateDiscoveryLearning(enabled, owner: owner, key: key)
                if let enabled {
                    learning = enabled
                } else {
                    pendingResetKey = nil
                    resetDone = true
                }
            } catch is CancellationError {
                return
            } catch {
                guard model.discoverySettingsOwner == owner else { return }
                writeFailed = true
            }
        }
    }
}
