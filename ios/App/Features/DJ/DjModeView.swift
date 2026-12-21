import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// Now Playing in DJ mode: the track on air, the scrubber and transport, the
/// booth, the references and the route.
struct DjModeView: View {
    let resolved: CurrentTrackDisplay

    var body: some View {
        ScreenHost(make: DjWorkspaceModel.init) { DjModeContent(resolved: resolved, model: $0) }
    }
}

private struct DjModeContent: View {
    let resolved: CurrentTrackDisplay
    @Bindable var model: DjWorkspaceModel

    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: design.density.spaceXl) {
                DjNotice(model: model)

                HStack(spacing: design.density.spaceMd) {
                    MediaArtwork(path: resolved.artwork, tier: .hero, seed: resolved.title)
                        .frame(width: 88, height: 88)
                        .clipShape(.rect(cornerRadius: DesignTokens.radiusSm))
                        .overlay {
                            RoundedRectangle(cornerRadius: DesignTokens.radiusSm)
                                .stroke(design.palette.hairlineSoft.swiftUIColor, lineWidth: 1)
                        }
                    VStack(alignment: .leading, spacing: design.density.spaceXs) {
                        Text(resolved.title)
                            .font(design.font(.h2, weight: .bold))
                            .lineLimit(2)
                        Text(resolved.artist)
                            .font(design.font(.body))
                            .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                VStack(spacing: design.density.spaceSm) {
                    PlayerPositionScrubber()
                    NowPlayingTransport(showsShuffleAndRepeat: false)
                        .padding(.horizontal, design.density.spaceXl)
                }

                DjBoothCard()
                DjReferencesSection(model: model)
                DjRouteSection()
            }
            .padding(.horizontal, design.density.spaceXl)
            .padding(.vertical, design.density.spaceMd)
            .frame(maxWidth: .infinity)
        }
        .modifier(ReportsNowPlayingScrollTop())
        .djSourcePicker(model: model)
    }
}
