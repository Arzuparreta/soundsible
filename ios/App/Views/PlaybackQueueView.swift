import SoundsibleContract
import SoundsibleCore
import SwiftUI

struct PlaybackQueueView: View {
    @Environment(PlayerModel.self) private var player
    @Environment(OfflineStore.self) private var offline
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let upcoming = Dictionary(grouping: player.queue.upcoming, by: \.lane)
        NavigationStack {
            List {
                if let requests = upcoming[.manual] {
                    Section {
                        rows(requests)
                    } header: {
                        sectionHeading("nowPlaying.manualQueue") {
                            Button(StationMessages.shell("nowPlaying.clearRequestsAction"), role: .destructive) {
                                player.clearRequests()
                            }
                            .accessibilityLabel(StationMessages.shell("nowPlaying.clearManualQueue"))
                        }
                    }
                }

                if upcoming[.context] != nil || player.queue.repeatsContext {
                    contextSection(upcoming[.context] ?? [])
                }

                if upcoming[.generated] != nil || player.radioSeed != nil {
                    radioSection(upcoming[.generated] ?? [])
                }
            }
            .listStyle(.plain)
            .overlay {
                if upcoming.isEmpty, !player.queue.repeatsContext, player.radioSeed == nil {
                    ContentUnavailableView(
                        StationMessages.shell("nowPlaying.queueEmpty"), systemImage: "music.note.list"
                    )
                }
            }
            .navigationTitle(StationMessages.shell("nowPlaying.queue"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private func contextSection(_ entries: [QueueOccurrence]) -> some View {
        let title = player.queue.contextTitle ?? StationMessages.shell("nowPlaying.contextUntitled")
        return Section {
            if entries.isEmpty {
                Text(StationMessages.shell("nowPlaying.contextNoUpcoming"))
                    .foregroundStyle(.secondary)
            }
            rows(entries)
        } header: {
            HStack {
                Text(title).accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    Button(role: .destructive) {
                        player.removeContext()
                    } label: {
                        Label(message("nowPlaying.contextRemove", name: "name", value: title), systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Options for \(title)")
            }
        }
    }

    private func radioSection(_ entries: [QueueOccurrence]) -> some View {
        Section {
            if let seed = player.radioSeed {
                Text(message("nowPlaying.radioBasedOn", name: "title", value: seed.title))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if entries.isEmpty, player.isPlanningRadio {
                    ProgressView().accessibilityLabel(StationMessages.shell("omnibar.findingMore"))
                }
            }
            rows(entries)
        } header: {
            sectionHeading("nowPlaying.radioQueue") {
                Button(StationMessages.shell("nowPlaying.stopRadioAction")) {
                    player.stopRadio()
                }
                .accessibilityLabel(StationMessages.shell("nowPlaying.stopRadio"))
            }
        }
    }

    private func sectionHeading<Control: View>(_ key: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(StationMessages.shell(key)).accessibilityAddTraits(.isHeader)
            Spacer()
            control()
        }
    }

    private func rows(_ entries: [QueueOccurrence]) -> some View {
        ForEach(Array(entries.enumerated()), id: \.element.id) { index, occurrence in
            let item = occurrence.item
            HStack {
                Button {
                    player.playUpcoming(occurrence.id)
                } label: {
                    ArtworkMediaRow(
                        title: item.title, subtitle: item.subtitle, artwork: item.artworkURL,
                        duration: item.durationSec, isDownloaded: offline.isAvailableOffline(item)
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Menu {
                    if index > 0 {
                        Button(StationMessages.shell("musicList.moveUp"), systemImage: "arrow.up") {
                            player.swapUpcoming(occurrence.id, entries[index - 1].id)
                        }
                    }
                    if index + 1 < entries.count {
                        Button(StationMessages.shell("musicList.moveDown"), systemImage: "arrow.down") {
                            player.swapUpcoming(occurrence.id, entries[index + 1].id)
                        }
                    }
                    Button(role: .destructive) {
                        player.removeUpcoming(occurrence.id)
                    } label: {
                        Label(StationMessages.shell("nowPlaying.removeFromQueue"), systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Options for \(item.title)")
            }
        }
    }

    private func message(_ key: String, name: String, value: String) -> String {
        StationMessages.text(Message(catalogue: "shell", key: key, params: [name: value]))
    }
}
