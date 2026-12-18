import Foundation
import SoundsibleContract
import SoundsibleCore

/// Keeps a generated runway behind the Program once its context runs out,
/// and the account default that decides whether it does.
@MainActor
@Observable
final class AutoplayProgram: PlaybackCollaborator {
    @ObservationIgnored weak var playerRef: PlaybackController?

    private(set) var isSupported = false
    private(set) var preference = AutoplayPreference()
    private(set) var canEditDefault = false
    private(set) var settingsError: String?

    @ObservationIgnored private var settingsTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var refillTask: Task<Void, Never>?
    @ObservationIgnored private var planningRef: Ref?
    @ObservationIgnored private var exhaustedRequest: CommandRequest?
    /// Playback ended with nothing queued; the next runway starts it again.
    @ObservationIgnored var waiting = false

    var isEnabled: Bool { preference.isEnabled }
    var isPlanning: Bool { refillTask != nil }
    var accountDefault: Bool? { preference.accountDefault }
    var isLoadingDefault: Bool { settingsTask != nil }
    var isSavingDefault: Bool { saveTask != nil }

    func configure(supported: Bool, canEditDefault: Bool = false) {
        isSupported = supported
        self.canEditDefault = supported && canEditDefault
        if !self.canEditDefault {
            saveTask?.cancel()
            saveTask = nil
        }
        guard supported else {
            settingsTask?.cancel()
            settingsTask = nil
            settingsError = nil
            preference = AutoplayPreference()
            player.queueDidChange()
            return
        }
        refreshDefault()
    }

    func refreshDefault() {
        guard isSupported, settingsTask == nil, saveTask == nil,
              let client = player.client, let station = player.connection else { return }
        settingsError = nil
        settingsTask = Task { [weak self] in
            do {
                let enabled = try await client.autoplayDefault(using: station)
                guard let self, !Task.isCancelled, self.player.connection == station else { return }
                self.settingsTask = nil
                let wasEnabled = self.isEnabled
                self.preference.loadDefault(enabled, hasPlayback: self.player.queue.current != nil)
                if self.isEnabled != wasEnabled {
                    self.exhaustedRequest = nil
                    self.player.queueDidChange()
                }
            } catch {
                guard let self, !Task.isCancelled, self.player.connection == station else { return }
                self.settingsTask = nil
                self.settingsError = "common.loadFailed"
            }
        }
    }

    func setDefault(_ enabled: Bool) {
        guard canEditDefault, saveTask == nil,
              let previous = accountDefault, previous != enabled,
              let client = player.client, let station = player.connection else { return }
        settingsTask?.cancel()
        settingsTask = nil
        settingsError = nil
        saveTask = Task { [weak self] in
            do {
                try await client.setAutoplayDefault(enabled, using: station)
                guard let self, !Task.isCancelled, self.player.connection == station else { return }
                self.saveTask = nil
                self.preference.saveDefault(enabled, hasPlayback: self.player.queue.current != nil)
            } catch {
                guard let self, !Task.isCancelled, self.player.connection == station else { return }
                self.saveTask = nil
                self.settingsError = "settings.toast.notSaved"
            }
        }
    }

    /// The listener's choice for this playback, over the account default.
    func setEnabled(_ enabled: Bool) {
        guard isSupported, player.radio.seed == nil else { return }
        preference.setOverride(enabled)
        exhaustedRequest = nil
        player.queueDidChange()
    }

    /// Radio replaces autoplay for the rest of this playback.
    func overrideForRadio() {
        preference.setOverride(false)
    }

    func reset() {
        preference.beginPlayback()
        exhaustedRequest = nil
        waiting = false
        cancelPlan()
    }

    func cancelPlan() {
        refillTask?.cancel()
        refillTask = nil
        planningRef = nil
    }

    func refillWhenNeeded() {
        let player = self.player
        guard !player.dj.isActive,
              isSupported, isEnabled, player.radio.seed == nil, player.repeatMode == .off,
              player.queue.current?.kind != "podcast_episode",
              let client = player.client, let station = player.connection else {
            cancelPlan()
            player.queue.clearAutoplay()
            waiting = false
            return
        }
        let request = player.queue.autoplayPlanRequest
        if planningRef != request?.ref { cancelPlan() }
        guard refillTask == nil, let request, exhaustedRequest != request else { return }

        planningRef = request.ref
        refillTask = Task { [weak self] in
            do {
                var response = try await client.sendCommand(.plan, request, using: station)
                if response.plan?.emptyReason == .temporaryFailure {
                    let delay = min(max(response.plan?.retryAfter ?? 2, 1), 5)
                    try await Task.sleep(for: .seconds(delay))
                    response = try await client.sendCommand(.plan, request, using: station)
                }
                guard let self, !Task.isCancelled else { return }
                self.refillTask = nil
                self.planningRef = nil
                let queue = self.player.queue
                var existing = Set(queue.planningExclusions)
                let runway = (response.plan?.items ?? []).compactMap(\.playbackItem).filter {
                    guard let ref = $0.radioRef else { return false }
                    return existing.insert(ref).inserted
                }
                if runway.isEmpty {
                    self.exhaustedRequest = request
                    self.waiting = false
                    return
                }
                self.exhaustedRequest = nil
                self.player.queue.appendGenerated(
                    Array(runway.prefix(request.limit ?? autoplayRunwayTarget)),
                    from: .autoplay
                )
                self.player.queueDidChange()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.refillTask = nil
                self.planningRef = nil
                self.exhaustedRequest = request
                self.waiting = false
                Log.playback.debug("Autoplay planning failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
