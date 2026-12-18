import AVKit
import MediaPlayer
import SoundsibleContract
import SoundsibleCore
import SwiftUI

/// Resolves the current track against the collection once per track instead of
/// on every render. Both the mini player and Now Playing read it from `body`,
/// which re-runs on every playback state change.
@MainActor
final class CurrentDisplayCache {
    private var item: PlayableItem?
    private var hadCollection = false
    private var primed = false
    private var value = CurrentTrackDisplay(item: nil, collection: nil)

    /// The display for `item`. It is recomputed when the item changes, or when
    /// the collection arrives after the item was first resolved without it.
    func display(for item: PlayableItem?, collection: () -> SyncCollection?) -> CurrentTrackDisplay {
        let current = collection()
        let hasCollection = current != nil
        if primed, self.item == item, hadCollection == hasCollection { return value }
        value = CurrentTrackDisplay(item: item, collection: current)
        self.item = item
        hadCollection = hasCollection
        primed = true
        return value
    }
}

/// Player labels whose catalogue keys may be missing on a build: the English
/// text stands in rather than the raw key.
enum PlayerText {
    static func shell(_ key: String, _ fallback: String) -> String {
        let full = "shell.\(key)"
        let value = StationMessages.localized(full)
        return value == full ? fallback : value
    }
}

/// System AirPlay / Bluetooth / headphone route picker.
struct RoutePickerButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .secondaryLabel
        picker.activeTintColor = .tintColor
        return picker
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        MPVolumeView()
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {}
}

extension RepeatMode {
    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}
