import SoundsibleCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @State private var showNowPlaying = false

    var body: some View {
        switch model.phase {
        case .checking:
            ProgressView().controlSize(.large)

        case .unpaired:
            PairingView()

        case let .paired(connection):
            ZStack(alignment: .bottom) {
                NavigationStack {
                    BrowseView(itemID: nil, title: connection.label)
                        .navigationDestination(for: ContentPageScreen.Destination.self) {
                            ContentPageScreen(destination: $0)
                        }
                }
                if player.current != nil {
                    MiniPlayerBar { showNowPlaying = true }
                }
            }
            .sheet(isPresented: $showNowPlaying) {
                NowPlayingView()
            }
        }
    }
}

extension View {
    /// Room at the bottom of a screen for the mini player floating over it.
    ///
    /// Every screen pushed onto the navigation stack needs it. A safe-area
    /// inset on the stack itself does not reach the screens pushed onto it,
    /// and only the browse list had padding, so Settings' last section sat
    /// under the mini player.
    func reservesMiniPlayerSpace() -> some View {
        modifier(MiniPlayerSpace())
    }
}

private struct MiniPlayerSpace: ViewModifier {
    @Environment(PlayerModel.self) private var player

    func body(content: Content) -> some View {
        content.safeAreaPadding(.bottom, player.current == nil ? 0 : 72)
    }
}

/// The strip above the tab bar. Tapping it opens the full player.
struct MiniPlayerBar: View {
    @Environment(PlayerModel.self) private var player
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.title ?? "")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if let error = player.playbackError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                } else {
                    Text(player.current?.artist ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)

            Button {
                player.toggle()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
            }
            .buttonStyle(.plain)

            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill").font(.title3)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        // Liquid Glass rather than a material: built against the iOS 26 SDK this
        // is what floats-above-content is supposed to look like, and it picks up
        // the same lighting as the navigation bar behind it.
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .padding(.horizontal, 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}
