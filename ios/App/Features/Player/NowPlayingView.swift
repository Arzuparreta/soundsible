import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The player surface: the artwork-derived backdrop, a header with the
/// Normal / DJ switch, the stage (or DJ mode), and Lyrics and Queue as panels
/// inside it, with the dock that opens them.
struct NowPlayingView: View {
    @Environment(AppModel.self) private var app
    @Environment(PlaybackController.self) private var player
    @State private var cache = CurrentDisplayCache()
    let initialPanel: NowPlayingModel.Panel

    init(initialPanel: NowPlayingModel.Panel = .stage) {
        self.initialPanel = initialPanel
    }

    var body: some View {
        let resolved = cache.display(for: player.current) { app.collectionStore.collection }
        ScreenHost(make: { [initialPanel] in NowPlayingModel(panel: initialPanel) }) {
            NowPlayingSurface(resolved: resolved, model: $0)
        }
        .artworkAccent(for: resolved.artwork)
    }
}

private struct NowPlayingSurface: View {
    let resolved: CurrentTrackDisplay

    @Environment(PlaybackController.self) private var player
    @State private var model: NowPlayingModel
    @State private var interactions = PageInteractionController()

    init(resolved: CurrentTrackDisplay, model: NowPlayingModel) {
        self.resolved = resolved
        _model = State(initialValue: model)
    }

    var body: some View {
        @Bindable var model = model
        ZStack {
            PlayerBackdrop {
                MediaArtwork(path: resolved.artwork, tier: .card, seed: resolved.title)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            VStack(spacing: 0) {
                NowPlayingHeader(model: model, resolved: resolved, interactions: interactions)
                content
                NowPlayingDock(model: model)
            }
            .frame(maxWidth: 560)
        }
        // Keep the grabber hidden so no horizontal line overlaps the Normal / DJ switch.
        .presentationDragIndicator(.hidden)
        .pageInteractions(interactions)
        .background {
            Color.clear
                .sheet(item: $model.activeSheet) { sheet in
                    switch sheet {
                    case .connect:
                        ConnectSheet()
                    case .djWorkspace:
                        NavigationStack {
                            DjWorkspaceView()
                                .toolbar {
                                    ToolbarItem(placement: .confirmationAction) {
                                        Button(StationMessages.native("common.done")) { model.activeSheet = nil }
                                    }
                                }
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.panel {
        case .stage:
            if player.dj.isActive {
                DjModeView(resolved: resolved)
            } else {
                NowPlayingStage(resolved: resolved, model: model, interactions: interactions)
            }
        case .lyrics:
            NowPlayingPanel(resolved: resolved) { LyricsPanel() }
        case .queue:
            NowPlayingPanel(resolved: resolved) { QueuePanel() }
        }
    }
}

/// A panel sitting inside the surface, under a compact now-playing header.
private struct NowPlayingPanel<Content: View>: View {
    let resolved: CurrentTrackDisplay
    @ViewBuilder var content: () -> Content

    @Environment(AppModel.self) private var app
    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: design.density.spaceMd) {
                MediaArtwork(path: resolved.artwork, tier: .thumbnail, seed: resolved.title)
                    .frame(width: 44, height: 44)
                    .clipShape(.rect(cornerRadius: DesignTokens.radiusSm))
                VStack(alignment: .leading, spacing: design.density.space2xs) {
                    Text(player.current == nil ? StationMessages.shell("nowPlaying.nothingPlaying") : resolved.title)
                        .font(design.font(.body, weight: .semibold))
                        .lineLimit(1)
                    Text(resolved.artist)
                        .font(design.font(.label))
                        .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button {
                    app.haptics.impact(.light)
                    player.toggle()
                } label: {
                    IconView(player.isPlaying ? .pauseFilled : .playFilled, size: 24)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? StationMessages.shell("common.pause") : StationMessages.shell("common.play"))
            }
            .padding(.horizontal, design.density.spaceXl)
            .padding(.vertical, design.density.spaceSm)

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
