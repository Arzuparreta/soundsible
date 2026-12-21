import Foundation

/// Drag-down-to-dismiss, as arithmetic: the web's `ui_web/src/lib/dismissSwipe.ts`
/// for a sheet that leaves downwards, with the same thresholds, so Now Playing
/// closes on the iPhone app from the same drags that close it in the browser.
///
/// The view feeds it the drag's translation from where the finger went down
/// and, on release, the downward velocity; it answers how far the surface has
/// followed and whether the release dismisses it.
public struct DismissSwipe: Equatable, Sendable {
    /// How far a deliberate drag must travel before it counts as a dismissal.
    public static let distance: Double = 72
    /// A short flick dismisses too, if it was fast enough to mean it.
    public static let flickDistance: Double = 28
    /// Points per second downwards: the web's 0.45 px/ms.
    public static let flickVelocity: Double = 450
    /// Travel that claims the drag once it clearly reads as downward.
    public static let activate: Double = 2
    /// Travel across the axis that hands the drag back to whatever owns it.
    public static let crossCancel: Double = 6
    /// How much longer down than across a drag must be to count.
    public static let axisBias: Double = 1.5

    public private(set) var isTracking = false
    public private(set) var isCaptured = false
    /// How far down the surface follows the finger, never negative.
    public private(set) var offset: Double = 0

    public init() {}

    /// A drag starts. `enabled` is false when the drag belongs to something
    /// else: content scrolled away from its top, or a panel that scrolls itself.
    public mutating func begin(enabled: Bool) {
        isTracking = enabled
        isCaptured = false
        offset = 0
    }

    /// The finger moved: `dx` and `dy` are the travel since it went down.
    @discardableResult
    public mutating func move(dx: Double, dy: Double) -> Double {
        guard isTracking else { return offset }
        let drift = abs(dx)
        if !isCaptured {
            if drift > abs(dy) {
                // Across the axis: this belongs to whatever is under the finger.
                if drift > Self.crossCancel { isTracking = false }
                return offset
            }
            // Upwards is somebody else's gesture: a sheet does not dismiss upwards.
            if dy < -Self.activate {
                isTracking = false
                return offset
            }
            if dy <= Self.activate || dy <= drift * Self.axisBias { return offset }
            isCaptured = true
        }
        offset = max(0, dy)
        return offset
    }

    /// The finger lifted, moving down at `velocity` points per second.
    /// Returns whether the surface should dismiss.
    public mutating func end(velocity: Double) -> Bool {
        let dismiss = isCaptured
            && (offset > Self.distance || (offset > Self.flickDistance && velocity > Self.flickVelocity))
        cancel()
        return dismiss
    }

    public mutating func cancel() {
        isTracking = false
        isCaptured = false
        offset = 0
    }
}
