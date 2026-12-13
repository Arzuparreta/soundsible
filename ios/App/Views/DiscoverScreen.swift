import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct DiscoverScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player

    @State private var discovery = DiscoveryPageState()
    @State private var interactions = PageInteractionController()
    @State private var selectedSectionID: String?
    @State private var expandedShelf: PageRenderer.ExpandedShelf?
    @State private var refreshTicket = UUID()
    private let design = DesignAppearance()

    private var context: DiscoveryPageState.Context? {
        guard model.capabilities.contains(.discoveryPages),
              case let .paired(station) = model.phase else { return nil }
        return .init(surface: .discover, owner: model.cacheOwner(for: station), revision: model.discoveryRevision)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: design.density.spaceLg) {
                StationUpdateBanner()
                    .padding(.horizontal, design.density.gutter)

                if let visiblePage = discovery.visiblePage {
                    let sections = visiblePage.sections.filter { !$0.cards.isEmpty }
                    if sections.count > 1 {
                        sectionChips(sections: sections)
                            .padding(.horizontal, design.density.gutter)
                    }

                    let filteredPage = filterSections(of: visiblePage)
                    if filteredPage.sections.contains(where: { !$0.cards.isEmpty }) {
                        let expandable = Set(filteredPage.sections.filter { $0.cards.count > 5 }.map(\.id))
                        PageRenderer(
                            page: selectedSectionID == nil ? preview(of: filteredPage) : filteredPage,
                            interactions: interactions,
                            expandableSections: selectedSectionID == nil ? expandable : [],
                            onExpandSection: { section, title in
                                expandedShelf = PageRenderer.ExpandedShelf(id: section.id, title: title)
                            },
                            isDiscover: true,
                            onFeedback: { verb, ref in
                                Task { await sendFeedback(verb, ref: ref) }
                            },
                            feedbackBusy: discovery.feedbackBusy
                        )
                    } else if !visiblePage.partial && !discovery.loading && discovery.failure == nil {
                        ContentUnavailableView(StationMessages.main("searchHome.empty"), systemImage: "sparkles")
                            .padding(.top, 40)
                    }

                    if let notice = visiblePage.notice.map(StationMessages.text), !notice.isEmpty {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, design.density.gutter)
                    }

                    if visiblePage.partial && discovery.failure == nil {
                        retryRow(StationMessages.main("searchHome.error"))
                    }
                } else if discovery.loading {
                    VStack(spacing: 18) {
                        SkeletonSection(layout: .rail(count: 4), loadingLabel: StationMessages.main("searchHome.preparing"))
                        SkeletonSection(layout: .rail(count: 4), loadingLabel: StationMessages.main("searchHome.preparing"))
                    }
                    .padding(.horizontal, design.density.gutter)
                } else if let failure = discovery.failure {
                    retryRow(failure)
                } else {
                    ContentUnavailableView(StationMessages.main("searchHome.empty"), systemImage: "sparkles")
                        .padding(.top, 40)
                }
            }
            .padding(.vertical, 12)
        }
        .navigationTitle(StationMessages.native("nav.discover"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    model.haptics.impact(.light)
                    refreshTicket = UUID()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(discovery.loading)
                .accessibilityLabel(StationMessages.main("searchHome.refresh"))
            }
        }
        .safeAreaInset(edge: .bottom) { feedbackUndoBar }
        .navigationDestination(item: $expandedShelf) { shelf in
            expandedShelfView(shelf)
        }
        .pageInteractions(interactions)
        .task(id: DiscoveryTaskID(context: context, refresh: refreshTicket)) {
            await loadDiscovery(refresh: true)
        }
        .refreshable {
            await loadDiscovery(refresh: true)
        }
    }

    private struct DiscoveryTaskID: Equatable {
        let context: DiscoveryPageState.Context?
        let refresh: UUID
    }

    private func sectionChips(sections: [PageSection]) -> some View {
        var options = [ChipOption<String?>(value: nil, label: StationMessages.main("search.tabAll"))]
        for section in sections {
            if let title = section.title.map(StationMessages.text), !title.isEmpty {
                options.append(ChipOption(value: section.id, label: title, count: section.cards.count))
            }
        }
        return ScrollView(.horizontal) {
            ChipGroup(
                label: StationMessages.native("nav.discover"),
                options: options,
                selection: $selectedSectionID
            )
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func expandedShelfView(_ shelf: PageRenderer.ExpandedShelf) -> some View {
        ScrollView {
            if let page = discovery.visiblePage,
               let section = page.sections.first(where: { $0.id == shelf.id }),
               !section.cards.isEmpty {
                PageRenderer(
                    page: PageRenderer.expandedPage(page, section: section),
                    interactions: interactions,
                    isDiscover: true,
                    onFeedback: { verb, ref in Task { await sendFeedback(verb, ref: ref) } },
                    feedbackBusy: discovery.feedbackBusy
                )
            } else {
                ContentUnavailableView(StationMessages.main("searchHome.sectionEmpty"), systemImage: "music.note.list")
            }
        }
        .navigationTitle(shelf.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { feedbackUndoBar }
        .pageInteractions(interactions)
    }

    @ViewBuilder
    private var feedbackUndoBar: some View {
        if model.canWriteLibrary, discovery.context == context,
           discovery.failedCommand != nil || discovery.pendingUndo != nil {
            HStack {
                Text(StationMessages.main(discovery.failedCommand != nil ? "trackActions.feedbackFailed" : "trackActions.feedbackSaved"))
                    .font(.footnote)
                Spacer()
                if let command = discovery.failedCommand {
                    Button(StationMessages.shell("common.retry")) {
                        Task { await sendFeedback(command.verb, ref: command.ref) }
                    }
                    .disabled(discovery.feedbackBusy)
                    Button {
                        discovery.failedCommand = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(StationMessages.shell("common.cancel"))
                } else if let undo = discovery.pendingUndo {
                    Button(StationMessages.shell("common.undo")) {
                        Task { await sendFeedback(.undoDiscoveryFeedback, ref: undo) }
                    }
                    .disabled(discovery.feedbackBusy)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.regularMaterial)
        }
    }

    private func retryRow(_ message: String) -> some View {
        NoticeBanner(
            tone: .warning,
            message: message,
            actionTitle: StationMessages.shell("common.retry")
        ) {
            refreshTicket = UUID()
        }
        .padding(.horizontal, design.density.gutter)
    }

    private func filterSections(of page: Page) -> Page {
        guard let selectedSectionID else { return page }
        var copy = page
        copy.sections = page.sections.filter { $0.id == selectedSectionID }
        return copy
    }

    private func preview(of page: Page) -> Page {
        var copy = page
        for idx in copy.sections.indices {
            copy.sections[idx].cards = Array(copy.sections[idx].cards.prefix(5))
        }
        return copy
    }

    private func loadDiscovery(refresh: Bool) async {
        guard let context, case let .paired(station) = model.phase else { return }
        await discovery.load(context, client: model.client, station: station, refresh: refresh) {
            self.context == context
        }
    }

    private func sendFeedback(_ verb: CommandVerb, ref: Ref) async {
        guard model.canWriteLibrary, let context, discovery.context == context,
              case let .paired(station) = model.phase else { return }
        let command = DiscoveryPageState.Command(verb: verb, ref: ref)
        do {
            try await discovery.send(command, client: model.client, station: station) {
                self.context == context && model.phase == .paired(station) && model.canWriteLibrary
            }
        } catch {
            if !Task.isCancelled && self.context == context {
                discovery.failedCommand = command
            }
        }
    }
}
