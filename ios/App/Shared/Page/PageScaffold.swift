import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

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
