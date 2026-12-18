import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct DiscoverScreen: View {
    @Environment(AppModel.self) private var model

    @State private var discovery = DiscoveryPageState()
    @State private var interactions = PageInteractionController()
    @State private var selectedSectionID: String?
    @State private var expandedShelf: PageRenderer.ExpandedShelf?
    @State private var refreshTicket = UUID()
    private let design = DesignAppearance()

    private var context: DiscoveryPageState.Context? {
        guard model.session.capabilities.contains(.discoveryPages),
              let station = model.session.pairedConnection else { return nil }
        return .init(surface: .discover, owner: model.session.cacheOwner(for: station), revision: model.accountSettings.discoveryRevision)
    }

    var body: some View {
        StationPageScrollView {
            if let visiblePage = discovery.visiblePage {
                let sections = visiblePage.sections.filter { !$0.cards.isEmpty }
                if sections.count > 1 {
                    sectionChips(sections: sections)
                }

                let filteredPage = visiblePage.filtering(sectionID: selectedSectionID)
                if filteredPage.sections.contains(where: { !$0.cards.isEmpty }) {
                    PageRenderer(
                        page: selectedSectionID == nil ? filteredPage.preview() : filteredPage,
                        interactions: interactions,
                        isSectionExpanded: { _ in selectedSectionID != nil },
                        expandableSections: selectedSectionID == nil ? filteredPage.expandableSectionIDs(limit: 5) : [],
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
                    RetryNoticeBanner(message: StationMessages.main("searchHome.error")) {
                        refreshTicket = UUID()
                    }
                }
            } else if discovery.loading {
                PageSkeletonPlaceholder(
                    layouts: [.rail(count: 4), .rail(count: 4, round: true)],
                    label: StationMessages.main("searchHome.preparing")
                )
            } else if let failure = discovery.failure {
                RetryNoticeBanner(message: failure) {
                    refreshTicket = UUID()
                }
            } else {
                ContentUnavailableView(StationMessages.main("searchHome.empty"), systemImage: "sparkles")
                    .padding(.top, 40)
            }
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
            ExpandedShelfView(
                page: discovery.visiblePage,
                shelf: shelf,
                interactions: interactions,
                isDiscover: true,
                onFeedback: { verb, ref in Task { await sendFeedback(verb, ref: ref) } },
                feedbackBusy: discovery.feedbackBusy
            ) {
                feedbackUndoBar
            }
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
        return ChipGroup(
            label: StationMessages.native("nav.discover"),
            options: options,
            selection: $selectedSectionID,
            axis: .horizontal
        )
    }

    @ViewBuilder
    private var feedbackUndoBar: some View {
        if model.session.canWriteLibrary, discovery.context == context,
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

    private func loadDiscovery(refresh: Bool) async {
        guard let context, let station = model.session.pairedConnection else { return }
        await discovery.load(context, client: model.client, station: station, refresh: refresh) {
            self.context == context
        }
    }

    private func sendFeedback(_ verb: CommandVerb, ref: Ref) async {
        guard model.session.canWriteLibrary, let context, discovery.context == context,
              let station = model.session.pairedConnection else { return }
        let command = DiscoveryPageState.Command(verb: verb, ref: ref)
        do {
            try await discovery.send(command, client: model.client, station: station) {
                self.context == context && model.session.phase == .paired(station) && model.session.canWriteLibrary
            }
        } catch {
            if !Task.isCancelled && self.context == context {
                discovery.failedCommand = command
            }
        }
    }
}
