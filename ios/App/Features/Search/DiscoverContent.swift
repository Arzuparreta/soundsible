import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// Discover's page: section chips, then the station's shelves. It is what
/// Search shows while the query is empty.
struct DiscoverContent: View {
    @Bindable var model: DiscoverModel
    @Bindable var interactions: PageInteractionController
    @State private var expandedShelf: PageRenderer.ExpandedShelf?
    private let design = DesignAppearance()

    private var discovery: DiscoveryPageState { model.discovery }

    var body: some View {
        content
            .navigationDestination(item: $expandedShelf) { shelf in
                ExpandedShelfView(
                    page: discovery.visiblePage,
                    shelf: shelf,
                    interactions: interactions,
                    isDiscover: true,
                    onFeedback: { verb, ref in Task { await model.sendFeedback(verb, ref: ref) } },
                    feedbackBusy: discovery.feedbackBusy
                ) {
                    DiscoverUndoBar(model: model)
                }
            }
            .task(id: model.loadID) {
                await model.loadFromTask()
            }
            .onChange(of: model.feedReadyRevision) {
                Task { await model.handleFeedReady() }
            }
            .onDisappear {
                model.noteDisappeared()
            }
    }

    @ViewBuilder
    private var content: some View {
        if let visiblePage = discovery.visiblePage {
            let sections = visiblePage.sections.filter { !$0.cards.isEmpty }
            VStack(alignment: .leading, spacing: design.density.spaceLg) {
                if sections.count > 1 {
                    sectionChips(sections: sections)
                }

                let filteredPage = visiblePage.filtering(sectionID: model.selectedSectionID)
                if filteredPage.sections.contains(where: { !$0.cards.isEmpty }) {
                    PageRenderer(
                        page: model.selectedSectionID == nil ? filteredPage.preview() : filteredPage,
                        interactions: interactions,
                        isSectionExpanded: { _ in model.selectedSectionID != nil },
                        expandableSections: model.selectedSectionID == nil ? filteredPage.expandableSectionIDs(limit: 5) : [],
                        onExpandSection: { section, title in
                            expandedShelf = PageRenderer.ExpandedShelf(id: section.id, title: title)
                        },
                        isDiscover: true,
                        onFeedback: { verb, ref in
                            Task { await model.sendFeedback(verb, ref: ref) }
                        },
                        feedbackBusy: discovery.feedbackBusy
                    )
                } else if !visiblePage.partial && !discovery.loading && discovery.failure == nil {
                    emptyState
                }

                if let notice = visiblePage.notice.map(StationMessages.text), !notice.isEmpty {
                    Text(notice)
                        .font(design.font(.caption))
                        .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                        .padding(.horizontal, design.density.gutter)
                }

                if visiblePage.partial && discovery.failure == nil {
                    RetryNoticeBanner(message: StationMessages.main("searchHome.error")) {
                        model.requestRefresh()
                    }
                }
            }
        } else if discovery.loading {
            PageSkeletonPlaceholder(
                layouts: [.rail(count: 4), .rail(count: 4, round: true)],
                label: StationMessages.main("searchHome.preparing")
            )
        } else if let failure = discovery.failure {
            RetryNoticeBanner(message: failure) {
                model.requestRefresh()
            }
        } else {
            emptyState
        }
    }

    private var emptyState: some View {
        EmptyState(icon: .similarMusic, title: StationMessages.main("searchHome.empty"))
            .padding(.top, design.density.space2xl)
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
            selection: $model.selectedSectionID,
            axis: .horizontal
        )
    }
}

/// The saved / failed feedback strip under Discover.
struct DiscoverUndoBar: View {
    @Bindable var model: DiscoverModel
    private let design = DesignAppearance()

    var body: some View {
        if model.showsFeedbackBar {
            let discovery = model.discovery
            HStack(spacing: design.density.spaceSm) {
                Text(StationMessages.main(discovery.failedCommand != nil ? "trackActions.feedbackFailed" : "trackActions.feedbackSaved"))
                    .font(design.font(.label))
                    .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                Spacer()
                if let command = discovery.failedCommand {
                    barButton(StationMessages.shell("common.retry")) {
                        Task { await model.sendFeedback(command.verb, ref: command.ref) }
                    }
                    Button {
                        discovery.failedCommand = nil
                    } label: {
                        IconView(.close, size: design.density.iconSm)
                            .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                            .frame(minWidth: design.density.controlH, minHeight: design.density.controlH)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(StationMessages.shell("common.cancel"))
                } else if let undo = discovery.pendingUndo {
                    barButton(StationMessages.shell("common.undo")) {
                        Task { await model.sendFeedback(.undoDiscoveryFeedback, ref: undo) }
                    }
                }
            }
            .padding(.horizontal, design.density.gutter)
            .padding(.vertical, design.density.spaceSm)
            .background(.regularMaterial)
        }
    }

    private func barButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(design.font(.label, weight: .semibold))
            .foregroundStyle(design.resolvedAccentInk.swiftUIColor)
            .disabled(model.discovery.feedbackBusy)
    }
}
