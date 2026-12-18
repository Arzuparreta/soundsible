import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

extension EnvironmentValues {
    /// A lyrics document to show in place of the station's, for snapshots.
    @Entry var lyricsPreview: LyricsDocument? = nil
}

/// Synced lyrics as a panel inside Now Playing.
struct LyricsPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    @Environment(\.lyricsPreview) private var preview
    @State private var manualRefresh = UUID()

    private struct SourceID: Hashable {
        let pairing: UUID
        let account: String?
        let occurrence: UUID?
        let ref: Ref
        let refreshToken: UUID
    }

    private var sourceID: SourceID? {
        guard model.session.capabilities.contains(.lyricsRead),
              model.session.pairedConnection != nil, let ref = player.lyricsRef else { return nil }
        return SourceID(
            pairing: model.session.pairingGeneration,
            account: model.session.lyricsAccountID,
            occurrence: player.queue.currentOccurrence?.id,
            ref: ref,
            refreshToken: manualRefresh
        )
    }

    var body: some View {
        let forceRefresh = manualRefresh != Self.initialToken
        VStack(spacing: 0) {
            panelHeader

            if let preview {
                TimedLyricsView(document: preview, canWrite: false, save: { _ in nil }, seek: { _ in })
            } else if let sourceID, let connection = model.session.pairedConnection {
                LyricsReader(
                    load: { refresh in
                        try await model.client.lyrics(ref: sourceID.ref, refresh: refresh, using: connection)
                    },
                    initialRefresh: forceRefresh,
                    canWrite: model.session.canWriteLibrary,
                    save: { offset in
                        guard self.sourceID == sourceID, model.session.canWriteLibrary else { throw CancellationError() }
                        let saved = try await model.client.setLyricsOffset(offset, ref: sourceID.ref, using: connection)
                        guard self.sourceID == sourceID else { throw CancellationError() }
                        return saved
                    },
                    seek: { seconds in
                        guard self.sourceID == sourceID else { return }
                        player.seek(to: seconds)
                    }
                )
                .id(sourceID)
            } else {
                Group {
                    if player.current == nil {
                        Text(StationMessages.main("lyricsPanel.noTrack"))
                    } else {
                        Text(StationMessages.native("lyrics.ineligible"))
                    }
                }
                .font(design.font(.body))
                .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var panelHeader: some View {
        HStack {
            Text(StationMessages.main("nowPlaying.lyricsLabel"))
                .font(design.font(.h2))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if model.session.capabilities.contains(.lyricsRead), player.lyricsRef != nil {
                Button {
                    manualRefresh = UUID()
                } label: {
                    IconView(.refresh, size: design.density.iconMd)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StationMessages.native("lyrics.refresh"))
            }
        }
        .padding(.horizontal, design.density.spaceXl)
        .padding(.top, design.density.spaceSm)
    }

    private static let initialToken = UUID()

    init() {
        _manualRefresh = State(initialValue: Self.initialToken)
    }
}

