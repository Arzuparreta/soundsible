import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The DJ workspace screen: the booth, its references and the route while a
/// session runs, and how to start one otherwise. Now Playing shows the same
/// sections in its DJ mode.
struct DjWorkspaceView: View {
    @Environment(PlaybackController.self) private var player
    @State private var model = DjWorkspaceModel()
    private let design = DesignAppearance()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: design.density.spaceXl) {
                DjNotice(model: model)
                if player.dj.session.isActive {
                    DjBoothCard()
                    DjReferencesSection(model: model)
                    DjRouteSection()
                } else {
                    DjStartSection(model: model)
                }
            }
            .padding(.horizontal, design.density.spaceLg)
            .padding(.vertical, design.density.spaceMd)
        }
        .soundsibleCanvas()
        .navigationTitle(StationMessages.native("nav.dj"))
        .navigationBarTitleDisplayMode(.inline)
        .djSourcePicker(model: model)
    }
}

extension View {
    /// Presents the source picker for a DJ screen's model.
    func djSourcePicker(model: DjWorkspaceModel) -> some View {
        modifier(DjSourcePickerModifier(model: model))
    }
}

private struct DjSourcePickerModifier: ViewModifier {
    @Bindable var model: DjWorkspaceModel
    @Environment(PlaybackController.self) private var player

    func body(content: Content) -> some View {
        content.sheet(isPresented: $model.showsSourcePicker) {
            DjSourcePickerSheet { tracks, label in
                await model.pick(tracks: tracks, label: label, player: player)
            }
        }
    }
}
