import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

extension Binding where Value == Bool {
    static func isPresent<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding<Bool>(
            get: { value.wrappedValue != nil },
            set: { if !$0 { value.wrappedValue = nil } }
        )
    }
}

extension View {
    func errorAlert(
        title: String = StationMessages.shell("common.loadFailed"),
        message: Binding<String?>
    ) -> some View {
        alert(title, isPresented: .isPresent(message)) {
            Button(StationMessages.native("common.ok"), role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }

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

struct BusyPillOverlay: View {
    var accessibilityLabel: String? = nil

    var body: some View {
        ProgressView()
            .accessibilityLabel(accessibilityLabel ?? StationMessages.shell("common.loading"))
            .padding()
            .background(.regularMaterial, in: .capsule)
            .padding()
            .allowsHitTesting(false)
    }
}

struct StationPageScrollView<Content: View>: View {
    @ViewBuilder let content: () -> Content
    private let design = DesignAppearance()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: design.density.spaceLg) {
                StationUpdateBanner()
                    .padding(.horizontal, design.density.gutter)
                content()
            }
            .padding(.vertical, design.density.spaceMd)
        }
    }
}

struct PageSkeletonPlaceholder: View {
    let layouts: [SkeletonLayout]
    var showFirstHeader: Bool = true
    var label: String = StationMessages.shell("common.loading")
    private let design = DesignAppearance()

    var body: some View {
        VStack(alignment: .leading, spacing: design.density.spaceLg) {
            ForEach(Array(layouts.enumerated()), id: \.offset) { idx, layout in
                SkeletonSection(
                    layout: layout,
                    showHeader: idx == 0 ? showFirstHeader : true,
                    loadingLabel: label
                )
            }
        }
        .padding(.horizontal, design.density.gutter)
    }
}

struct LoadFailureView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            ContentUnavailableView(
                StationMessages.shell("common.loadFailed"),
                systemImage: "wifi.exclamationmark",
                description: Text(message)
            )
            Button(StationMessages.shell("common.retry"), action: retry)
        }
    }
}

struct RetryNoticeBanner: View {
    var tone: DesignStatusTone = .warning
    let message: String
    var gutterPadded: Bool = true
    let retry: () -> Void
    private let design = DesignAppearance()

    var body: some View {
        NoticeBanner(
            tone: tone,
            message: message,
            actionTitle: StationMessages.shell("common.retry"),
            onAction: retry
        )
        .padding(.horizontal, gutterPadded ? design.density.gutter : 0)
    }
}

struct ExpandedShelfView<BottomInset: View>: View {
    let page: Page?
    let shelf: PageRenderer.ExpandedShelf
    @Bindable var interactions: PageInteractionController
    var isDiscover: Bool = false
    var onFeedback: ((CommandVerb, Ref) -> Void)? = nil
    var feedbackBusy: Bool = false
    @ViewBuilder var bottomInset: () -> BottomInset

    var body: some View {
        ScrollView {
            if let page, let expanded = page.expanded(sectionID: shelf.id) {
                PageRenderer(
                    page: expanded,
                    interactions: interactions,
                    isSectionExpanded: { _ in true },
                    isDiscover: isDiscover,
                    onFeedback: onFeedback,
                    feedbackBusy: feedbackBusy
                )
            } else {
                ContentUnavailableView(
                    StationMessages.main("searchHome.sectionEmpty"),
                    systemImage: "music.note.list"
                )
            }
        }
        .navigationTitle(shelf.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { bottomInset() }
        .pageInteractions(interactions)
    }
}

extension ExpandedShelfView where BottomInset == EmptyView {
    init(
        page: Page?,
        shelf: PageRenderer.ExpandedShelf,
        interactions: PageInteractionController
    ) {
        self.init(page: page, shelf: shelf, interactions: interactions, bottomInset: { EmptyView() })
    }
}

struct TrackListSection: View {
    let title: String
    let items: [PlayableItem]
    var collectionTitle: String? = nil
    var listeningSource: String? = nil
    var limit: Int? = nil
    @Bindable var interactions: PageInteractionController
    var onBeforePlay: ((PlayableItem) -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player
    @Environment(OfflineStore.self) private var offline

    var body: some View {
        let visible = limit.map { Array(items.prefix($0)) } ?? items
        if !visible.isEmpty {
            SectionView(title: title) {
                LazyVStack(spacing: 8) {
                    ForEach(Array(visible.enumerated()), id: \.offset) { idx, item in
                        SongRowView(
                            item: item,
                            isPlaying: player.isCurrent(item),
                            isDownloaded: offline.isAvailableOffline(item),
                            onTap: {
                                model.haptics.selection()
                                onBeforePlay?(item)
                                Task {
                                    do {
                                        try await player.playCollection(
                                            visible,
                                            startingAt: idx,
                                            title: collectionTitle,
                                            listeningSource: listeningSource
                                        )
                                    } catch {
                                        interactions.actionFailure = error.localizedDescription
                                    }
                                }
                            }
                        ) {
                            PlaybackRequestActions(item: item, actions: [.playNext, .addToQueue])
                        }
                    }
                }
            }
        }
    }
}

struct CollectionPlaybackButtons: View {
    let items: [PlayableItem]
    let title: String
    var showsShuffle: Bool = true
    var showsDj: Bool = true
    var djButtonTitle: String = StationMessages.main("autoMode.startDj")
    var playOverride: (@MainActor ([PlayableItem], Int, Bool) async throws -> Void)? = nil
    let onError: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player

    private var playableItems: [PlayableItem] {
        items.filter(\.isPlayable)
    }

    var body: some View {
        let tracks = playableItems
        if !tracks.isEmpty {
            ActionButton(StationMessages.shell("common.play"), systemImage: "play.fill", tone: .primary) {
                model.haptics.impact(.light)
                Task {
                    do {
                        if let playOverride {
                            try await playOverride(tracks, 0, false)
                        } else {
                            try await player.playCollection(tracks, startingAt: 0, title: title)
                        }
                    } catch {
                        onError(error.localizedDescription)
                    }
                }
            }
            if showsShuffle {
                ActionButton(StationMessages.shell("nowPlaying.shuffle"), systemImage: "shuffle") {
                    model.haptics.impact(.light)
                    let idx = tracks.indices.randomElement() ?? 0
                    Task {
                        do {
                            if let playOverride {
                                try await playOverride(tracks, idx, true)
                            } else {
                                try await player.playCollection(tracks, startingAt: idx, title: title, shuffled: true)
                            }
                        } catch {
                            onError(error.localizedDescription)
                        }
                    }
                }
            }
            if showsDj && model.session.canUseDj {
                ActionButton(djButtonTitle, systemImage: "wand.and.stars") {
                    model.haptics.impact(.medium)
                    Task {
                        do { try await player.dj.start(tracks: tracks, label: title) }
                        catch { onError(error.localizedDescription) }
                    }
                }
            }
        }
    }
}

struct CollectionPlaybackActionBar: View {
    let items: [PlayableItem]
    let title: String
    var showsShuffle: Bool = true
    var showsDj: Bool = true
    var djButtonTitle: String = StationMessages.main("autoMode.startDj")
    var playOverride: (@MainActor ([PlayableItem], Int, Bool) async throws -> Void)? = nil
    let onError: (String) -> Void

    var body: some View {
        ActionBar {
            CollectionPlaybackButtons(
                items: items,
                title: title,
                showsShuffle: showsShuffle,
                showsDj: showsDj,
                djButtonTitle: djButtonTitle,
                playOverride: playOverride,
                onError: onError
            )
        }
    }
}

struct DjTrackActions: View {
    let item: PlayableItem
    var fromCurrent: Bool = false
    let onError: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player

    var body: some View {
        if model.session.canUseDj, item.kind != "podcast_episode" {
            if fromCurrent {
                Button {
                    Task {
                        do { try await player.dj.startFromCurrent() }
                        catch { onError(error.localizedDescription) }
                    }
                } label: {
                    Label(StationMessages.main("musicExplorer.startDjFromCurrent"), systemImage: "wand.and.stars")
                }
            } else {
                Button {
                    Task {
                        do { try await player.dj.start(tracks: [item], label: item.title) }
                        catch { onError(error.localizedDescription) }
                    }
                } label: {
                    Label(StationMessages.main("musicExplorer.startDjFromSong"), systemImage: "wand.and.stars")
                }
                if player.dj.session.isActive {
                    Button {
                        Task {
                            do { try await player.dj.route.place(tracks: [item], beforeQueueID: nil) }
                            catch { onError(error.localizedDescription) }
                        }
                    } label: {
                        Label(StationMessages.main("autoMode.route.add"), systemImage: "plus.square.on.square")
                    }
                }
            }
        }
    }
}

struct StartRadioAction: View {
    let item: PlayableItem
    let onError: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player

    var body: some View {
        if model.session.capabilities.contains(.radio), item.radioRef != nil {
            Button {
                Task {
                    do { try await player.radio.start(from: item) }
                    catch { onError(error.localizedDescription) }
                }
            } label: {
                Label(StationMessages.shell("nowPlaying.radioQueue"), systemImage: "dot.radiowaves.left.and.right")
            }
        }
    }
}

struct RowOverflowMenu<Content: View>: View {
    let itemTitle: String
    @ViewBuilder var content: () -> Content
    private let design = DesignAppearance()

    var body: some View {
        Menu {
            content()
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: design.density.controlH, height: design.density.controlH)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("\(StationMessages.shell("common.more")): \(itemTitle)")
    }
}

struct RevealablePasswordField: View {
    let placeholder: String
    @Binding var text: String
    let contentType: UITextContentType
    @Binding var isRevealed: Bool

    var body: some View {
        HStack {
            Group {
                if isRevealed {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textContentType(contentType)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            Button {
                isRevealed.toggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(StationMessages.shell(isRevealed ? "password.hide" : "password.show"))
            }
            .buttonStyle(.borderless)
        }
    }
}

struct PasswordMismatchCaption: View {
    let password: String
    let repeatPassword: String

    var body: some View {
        if !repeatPassword.isEmpty && password != repeatPassword {
            Text(StationMessages.shell("password.mismatch"))
                .font(.caption)
                .foregroundStyle(.red)
        }
    }
}

struct FormNoticeBanner: View {
    var tone: DesignStatusTone = .danger
    let message: String
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        NoticeBanner(tone: tone, message: message, actionTitle: actionTitle, onAction: onAction)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
    }
}

struct FormNoticeSection: View {
    var tone: DesignStatusTone = .danger
    let message: String?
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        if let message {
            Section {
                FormNoticeBanner(tone: tone, message: message, actionTitle: actionTitle, onAction: onAction)
            }
        }
    }
}
