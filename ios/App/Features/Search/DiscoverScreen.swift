import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// Discover as its own screen: the same content Search shows while idle.
/// Kept until the Discover tab is removed from the shell.
struct DiscoverScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        DiscoverHost(model: DiscoverModel(app: app), haptics: app.haptics)
    }
}

private struct DiscoverHost: View {
    @State private var model: DiscoverModel
    @State private var interactions = PageInteractionController()
    private let haptics: HapticsService

    init(model: DiscoverModel, haptics: HapticsService) {
        _model = State(initialValue: model)
        self.haptics = haptics
    }

    var body: some View {
        StationPageScrollView {
            DiscoverContent(model: model, interactions: interactions)
        }
        .navigationTitle(StationMessages.native("nav.discover"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    haptics.impact(.light)
                    model.requestRefresh()
                } label: {
                    IconView(.refresh)
                }
                .disabled(model.discovery.loading)
                .accessibilityLabel(StationMessages.main("searchHome.refresh"))
            }
        }
        .safeAreaInset(edge: .bottom) { DiscoverUndoBar(model: model) }
        .pageInteractions(interactions)
        .refreshable {
            await model.load(refresh: true)
        }
    }
}
