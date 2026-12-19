#if canImport(SwiftUI)
import SwiftUI

/// The Now Playing backdrop: the current cover enlarged, blurred and washed
/// into the canvas, so the surface takes its colour from the music. With
/// reduced transparency the cover is dropped and the canvas stays plain.
public struct PlayerBackdrop<Artwork: View>: View {
    private let artwork: Artwork
    private let design = DesignAppearance()

    public init(@ViewBuilder artwork: () -> Artwork) {
        self.artwork = artwork()
    }

    public var body: some View {
        let canvas = design.palette.bgBase.swiftUIColor
        ZStack {
            canvas
            if !design.reduceTransparency {
                artwork
                    .scaleEffect(1.3)
                    .blur(radius: 48)
                    .saturation(1.15)
                    .opacity(design.isDark ? 0.55 : 0.42)
                LinearGradient(
                    colors: [canvas.opacity(0.25), canvas.opacity(0.78)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .clipped()
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
#endif
