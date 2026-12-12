/// The station default and the Autoplay choice for the current playback.
public struct AutoplayPreference: Sendable {
    public private(set) var accountDefault: Bool?
    private var playbackDefault: Bool?
    private var override: Bool?

    public init() {}

    public var isEnabled: Bool { override ?? playbackDefault ?? accountDefault ?? false }

    public mutating func beginPlayback() {
        playbackDefault = accountDefault
        override = nil
    }

    public mutating func setOverride(_ enabled: Bool) {
        override = enabled
    }

    public mutating func loadDefault(_ enabled: Bool, hasPlayback: Bool) {
        // Playback may have started before the first station read arrived.
        playbackDefault = hasPlayback ? (playbackDefault ?? accountDefault ?? enabled) : nil
        accountDefault = enabled
    }

    public mutating func saveDefault(_ enabled: Bool, hasPlayback: Bool) {
        playbackDefault = hasPlayback ? (playbackDefault ?? accountDefault ?? false) : nil
        accountDefault = enabled
    }
}
