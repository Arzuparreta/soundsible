import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

extension View {
    func artworkAccent(for path: MediaPath?) -> some View {
        modifier(ArtworkAccentModifier(path: path))
    }
}

private struct ArtworkAccentModifier: ViewModifier {
    let path: MediaPath?

    @Environment(PlaybackController.self) private var player
    @State private var accentSeed: SRGBColor?

    func body(content: Content) -> some View {
        content
            .environment(\.artworkAccentSeed, accentSeed)
            .task(id: path) {
                accentSeed = nil
                if let path {
                    let seed = await player.artworkSeed(for: path)
                    guard !Task.isCancelled else { return }
                    accentSeed = seed
                }
            }
    }
}
