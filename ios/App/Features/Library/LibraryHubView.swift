import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The Library tab: every destination once, including the ones that are not
/// in the tab bar.
struct LibraryHubView: View {
    let model: LibraryModel
    private let design = DesignAppearance()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: design.density.spaceMd) {
                if model.requiresStationUpdate {
                    StationUpdateBanner().padding(.horizontal, design.density.gutter)
                }
                if model.isLoadingCollection {
                    SkeletonSection(
                        layout: .rows(count: 8), showHeader: false,
                        loadingLabel: StationMessages.shell("common.loading")
                    )
                    .padding(.horizontal, design.density.gutter)
                } else if let message = model.collectionFailure {
                    if model.hubEntries.isEmpty {
                        EmptyState(
                            icon: .refresh,
                            title: StationMessages.shell("common.loadFailed"),
                            message: message,
                            actionTitle: StationMessages.shell("common.retry")
                        ) {
                            Task { await model.refresh() }
                        }
                    } else {
                        NoticeBanner(tone: .warning, message: message)
                            .padding(.horizontal, design.density.gutter)
                        LibraryHubList(entries: model.hubEntries)
                    }
                } else {
                    LibraryHubList(entries: model.hubEntries)
                }
            }
            .padding(.vertical, design.density.spaceMd)
        }
        .soundsibleCanvas()
        .navigationTitle(model.resolvedTitle)
        .navigationBarTitleDisplayMode(.large)
        .refreshable { await model.refresh() }
    }
}
