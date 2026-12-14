import SoundsibleContract
import SoundsibleCore
import SwiftUI

struct SearchHistoryView<Content: View>: View {
    @AppStorage private var savedHistory: Data
    @Binding var query: String
    let recordsMusic: Bool
    let prompt: String
    let submit: () -> Void
    private let content: Content

    init(
        owner: String, query: Binding<String>, recordsMusic: Bool, prompt: String,
        submit: @escaping () -> Void, @ViewBuilder content: () -> Content
    ) {
        _savedHistory = AppStorage(wrappedValue: Data(), SearchHistoryStorage.historyKey(owner: owner))
        _query = query
        self.recordsMusic = recordsMusic
        self.prompt = prompt
        self.submit = submit
        self.content = content()
    }

    private var history: RecentMusicSearches {
        (try? JSONDecoder().decode(RecentMusicSearches.self, from: savedHistory)) ?? RecentMusicSearches()
    }

    var body: some View {
        content
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
            .searchSuggestions {
                if recordsMusic, SearchHistoryPolicy.trimmedQuery(query).isEmpty,
                   history.enabled, !history.queries.isEmpty {
                    Section(StationMessages.shell("search.recentsSection")) {
                        ForEach(history.queries, id: \.utf16Values) { recent in
                            HStack {
                                Button {
                                    query = recent
                                    update { $0.commit(recent) }
                                } label: {
                                    Label(recent, systemImage: "magnifyingglass")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                Button {
                                    update { $0.remove(recent) }
                                } label: {
                                    Image(systemName: "xmark")
                                        .frame(minWidth: 44, minHeight: 44)
                                }
                                .accessibilityLabel(StationMessages.text(Message(
                                    catalogue: "main", key: "search.removeRecent", params: ["query": recent]
                                )))
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            .onSubmit(of: .search) {
                if recordsMusic {
                    update { $0.commit(query) }
                }
                submit()
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Toggle(isOn: Binding(
                            get: { history.enabled },
                            set: { enabled in update { $0.setEnabled(enabled) } }
                        )) {
                            Text(StationMessages.shell("settings.searchHistory"))
                        }
                        Button(role: .destructive) {
                            update { $0.clear() }
                        } label: {
                            Text(StationMessages.text(Message(
                                catalogue: "native", key: "search.clearHistory", params: [:]
                            )))
                        }
                        .disabled(history.queries.isEmpty)
                    } label: {
                        Label(StationMessages.shell("search.recentsSection"), systemImage: "clock.arrow.circlepath")
                    }
                }
            }
    }

    private func update(_ change: (inout RecentMusicSearches) -> Void) {
        let current = history
        var next = current
        change(&next)
        if next != current, let data = try? JSONEncoder().encode(next) {
            savedHistory = data
        }
    }
}

private extension String {
    var utf16Values: [UInt16] { Array(utf16) }
}
