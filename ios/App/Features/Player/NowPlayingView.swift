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
    @Environment(\.dismiss) private var dismiss
    @State private var model: NowPlayingModel
    @State private var interactions = PageInteractionController()
    @State private var swipe = DismissSwipe()
    @State private var swipeStart: CGPoint?
    @State private var headerFrame: CGRect = .zero
    @State private var dockFrame: CGRect = .zero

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
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { headerFrame = $0 }
                content
                NowPlayingDock(model: model)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dockFrame = $0 }
            }
            .frame(maxWidth: 560)
        }
        .simultaneousGesture(dismissDrag)
        .environment(model)
        // The surface closes from a downward drag anywhere on it, as on the
        // web. The system grabber stays hidden: it sat on the Normal / DJ
        // switch, and a tap on it dismissed the sheet.
        .presentationDragIndicator(.hidden)
        .presentationBackground(.clear)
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

    /// Drag down to close, with the web's thresholds (`DismissSwipe`). The
    /// header and dock always take it; the stage only while it is scrolled to
    /// its top; Lyrics and Queue scroll themselves.
    ///
    /// The system sheet already follows the finger, so this gesture moves
    /// nothing: offsetting the content as well moved it twice as far as the
    /// sheet and opened a blank gap above it. It only decides to close, at
    /// the web's 72 pt or a short fast flick, where the system's own release
    /// would snap the sheet back. A drag the system cancels never reaches
    /// `onEnded`; the next one starts over in `begin`.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                if swipeStart != value.startLocation {
                    swipeStart = value.startLocation
                    swipe.begin(enabled: swipeAllowed(from: value.startLocation))
                }
                swipe.move(dx: value.translation.width, dy: value.translation.height)
            }
            .onEnded { value in
                swipeStart = nil
                if swipe.end(velocity: value.velocity.height) { dismiss() }
            }
    }

    private func swipeAllowed(from point: CGPoint) -> Bool {
        if headerFrame.contains(point) || dockFrame.contains(point) { return true }
        return model.panel == .stage && model.contentAtTop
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

/// Tells Now Playing whether a scrolling stage sits at its top, where a
/// downward drag closes the player rather than scrolling it.
struct ReportsNowPlayingScrollTop: ViewModifier {
    @Environment(NowPlayingModel.self) private var model: NowPlayingModel?

    func body(content: Content) -> some View {
        content
            .onAppear { model?.contentAtTop = true }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y <= -geometry.contentInsets.top + 1
            } action: { _, atTop in
                model?.contentAtTop = atTop
            }
    }
}
