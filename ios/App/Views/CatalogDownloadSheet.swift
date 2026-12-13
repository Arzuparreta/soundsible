import SoundsibleContract
import SwiftUI

struct CatalogDownloadReview: Identifiable {
    let id = UUID()
    let ref: Ref
    let title: String
    let candidates: [DownloadCandidate]
}

struct CatalogDownloadSheet: View {
    let review: CatalogDownloadReview
    let select: (DownloadCandidate) -> Void
    let cancel: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(review.candidates, id: \.videoId) { candidate in
                        Button {
                            select(candidate)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(candidate.title)
                                if !candidate.channel.isEmpty {
                                    Text(candidate.channel)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text(review.title)
                }
            }
            .navigationTitle(StationMessages.main("search.chooseVersion"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.shell("common.cancel"), role: .cancel, action: cancel)
                }
            }
        }
    }
}

struct CatalogDownloadPresentation: ViewModifier {
    @Binding var review: CatalogDownloadReview?
    let select: (CatalogDownloadReview, DownloadCandidate) -> Void
    let disappear: () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: $review) { current in
                CatalogDownloadSheet(
                    review: current,
                    select: { select(current, $0) },
                    cancel: { review = nil }
                )
            }
            .onDisappear(perform: disappear)
    }
}
