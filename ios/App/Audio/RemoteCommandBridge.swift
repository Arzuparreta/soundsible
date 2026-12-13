import Foundation
import MediaPlayer
import SoundsibleCore

/// Wires the steering wheel, the dashboard, the lock screen and the headphone
/// button to the player.
///
/// Enabling and disabling commands is not cosmetic: head units and the lock
/// screen decide which buttons to draw from what is enabled here, so a command
/// left on that does nothing shows a button that does nothing.
///
/// Connected once for the life of the app. Unpairing leaves the targets in
/// place: they act on the player, which simply has nothing to play, and a
/// bridge that removed its targets on unpair stayed deaf after pairing again.
@MainActor
final class RemoteCommandBridge {
    /// Every handler runs on the main actor, whichever queue MediaPlayer used
    /// to deliver the command.
    struct Handlers {
        var play: @MainActor @Sendable () -> Void
        var pause: @MainActor @Sendable () -> Void
        var toggle: @MainActor @Sendable () -> Void
        var next: @MainActor @Sendable () -> Void
        var previous: @MainActor @Sendable () -> Void
        var seek: @MainActor @Sendable (Double) -> Void
        var skipForward: @MainActor @Sendable (Double) -> Void
        var skipBackward: @MainActor @Sendable (Double) -> Void
    }

    private let center = MPRemoteCommandCenter.shared()
    private var isConnected = false

    func connect(_ handlers: Handlers) {
        guard !isConnected else { return }
        isConnected = true

        Self.addTarget(center.playCommand) { _ in handlers.play() }
        Self.addTarget(center.pauseCommand) { _ in handlers.pause() }
        Self.addTarget(center.togglePlayPauseCommand) { _ in handlers.toggle() }
        Self.addTarget(center.nextTrackCommand) { _ in handlers.next() }
        Self.addTarget(center.previousTrackCommand) { _ in handlers.previous() }
        Self.addTarget(
            center.changePlaybackPositionCommand,
            value: { ($0 as? MPChangePlaybackPositionCommandEvent)?.positionTime }
        ) { position in
            if let position { handlers.seek(position) }
        }

        let interval = NSNumber(value: PodcastPolicy.skipSeconds)
        center.skipForwardCommand.preferredIntervals = [interval]
        center.skipBackwardCommand.preferredIntervals = [interval]
        Self.addTarget(
            center.skipForwardCommand,
            value: { ($0 as? MPSkipIntervalCommandEvent)?.interval }
        ) { interval in
            if let interval { handlers.skipForward(interval) }
        }
        Self.addTarget(
            center.skipBackwardCommand,
            value: { ($0 as? MPSkipIntervalCommandEvent)?.interval }
        ) { interval in
            if let interval { handlers.skipBackward(interval) }
        }

        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true

        // Never offered: this app has no rating, no bookmarking and no shuffle
        // surface on the lock screen, and a dead button is worse than none.
        center.ratingCommand.isEnabled = false
        center.likeCommand.isEnabled = false
        center.dislikeCommand.isEnabled = false
        center.bookmarkCommand.isEnabled = false
        center.changeShuffleModeCommand.isEnabled = false
        center.changeRepeatModeCommand.isEnabled = false
    }

    /// Reflect what the queue can currently do.
    ///
    /// A single track sitting alone in the queue must not show a next button on
    /// a car screen, and an episode of a podcast should offer a time jump
    /// instead of a track skip.
    func updateAvailability(hasNext: Bool, hasPrevious: Bool, isPodcast: Bool) {
        center.nextTrackCommand.isEnabled = hasNext && !isPodcast
        center.previousTrackCommand.isEnabled = hasPrevious && !isPodcast
        center.skipForwardCommand.isEnabled = isPodcast
        center.skipBackwardCommand.isEnabled = isPodcast
    }

    func updateSkipIntervals(back: Double, forward: Double) {
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: max(5, min(90, back)))]
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: max(5, min(90, forward)))]
    }

    /// Registers one command.
    ///
    /// `nonisolated` for the same reason as `NowPlayingPublisher.artwork(for:)`:
    /// a handler closure written in this main-actor class would carry main-actor
    /// isolation, and Swift 6 traps when MediaPlayer calls it from any other
    /// queue. Here the closure has no isolation; it reads what it needs from
    /// the event on the calling queue and then reaches the main actor itself.
    nonisolated private static func addTarget(
        _ command: MPRemoteCommand,
        value: @escaping @Sendable (MPRemoteCommandEvent) -> Double? = { _ in nil },
        perform: @escaping @MainActor @Sendable (Double?) -> Void
    ) {
        command.addTarget { event in
            let argument = value(event)
            if Thread.isMainThread {
                MainActor.assumeIsolated { perform(argument) }
            } else {
                Task { @MainActor in perform(argument) }
            }
            return .success
        }
    }
}
