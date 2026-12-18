import Foundation

/// A collaborator of `PlaybackController`: it owns its own state and reaches
/// the Program only through the controller that created it.
@MainActor
protocol PlaybackCollaborator: AnyObject {
    var playerRef: PlaybackController? { get set }
}

extension PlaybackCollaborator {
    func bind(to player: PlaybackController) {
        playerRef = player
    }

    /// The controller outlives every collaborator it creates.
    var player: PlaybackController {
        guard let playerRef else { preconditionFailure("A playback collaborator outlived its controller.") }
        return playerRef
    }
}
