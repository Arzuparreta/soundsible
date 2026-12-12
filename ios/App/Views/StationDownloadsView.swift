import SoundsibleContract
import SoundsibleCore
import SwiftUI

struct StationDownloadsView: View {
    private struct JobCommand: Equatable {
        let verb: CommandVerb
        let ref: Ref
    }

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var jobs: [DownloadJob]?
    @State private var loadError: String?
    @State private var commandError: String?
    @State private var command: JobCommand?
    @State private var refreshID: UUID?

    let connection: ServerConnection

    var body: some View {
        List {
            if let loadError {
                Section {
                    Label(jobs == nil ? "Couldn’t load the queue" : "Showing the last known queue",
                          systemImage: "exclamationmark.triangle")
                    Text(loadError).foregroundStyle(.secondary)
                    Button("Refresh") { Task { await refresh() } }
                        .disabled(refreshID != nil || command != nil)
                }
            }

            if let jobs, !jobs.isEmpty {
                ForEach(jobs, id: \.ref) { job in
                    row(job)
                }
            } else if loadError == nil {
                if jobs == nil {
                    ProgressView("Loading station downloads…")
                } else {
                    ContentUnavailableView(
                        "No station download jobs",
                        systemImage: "arrow.down.circle",
                        description: Text("Queued downloads will appear here.")
                    )
                }
            }
        }
        .navigationTitle("Station Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await refresh() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await refresh()
                do {
                    try await Task.sleep(for: .seconds(3))
                } catch {
                    return
                }
            }
        }
        .task(id: command) {
            if let command { await run(command) }
        }
        .alert("Couldn’t update the job", isPresented: Binding(
            get: { commandError != nil },
            set: { if !$0 { commandError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(commandError ?? "")
        }
    }

    private func row(_ job: DownloadJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(job.title).font(.headline)
            if let subtitle = job.subtitle {
                Text(subtitle).foregroundStyle(.secondary)
            }
            Text(status(of: job)).font(.subheadline)
            if job.status == .downloading {
                if let percent = job.progressPercent {
                    ProgressView(value: percent, total: 100)
                        .accessibilityLabel("Download progress")
                } else {
                    ProgressView().accessibilityLabel("Download in progress")
                }
            }
            if let detail = job.detail {
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                if job.actions.contains(.retryDownloadJob) {
                    Button("Retry") { request(.retryDownloadJob, job) }
                }
                if job.actions.contains(.cancelDownloadJob) {
                    Button(job.status == .failed || job.status == .interrupted ? "Remove" : "Cancel", role: .destructive) {
                        request(.cancelDownloadJob, job)
                    }
                }
            }
            .buttonStyle(.borderless)
            .disabled(loadError != nil || command != nil)
        }
        .padding(.vertical, 4)
    }

    private func status(of job: DownloadJob) -> LocalizedStringKey {
        switch job.status {
        case .pending: "Queued"
        case .failed: "Failed"
        case .interrupted: "Interrupted"
        case .downloading:
            switch job.phase {
            case .preparing: "Preparing"
            case .processing: "Processing"
            default: "Downloading"
            }
        case .unknown: "Status unavailable"
        }
    }

    private func request(_ verb: CommandVerb, _ job: DownloadJob) {
        guard command == nil, loadError == nil else { return }
        // A poll that began before the command must not overwrite its result.
        refreshID = nil
        command = JobCommand(verb: verb, ref: job.ref)
    }

    private func refresh(afterCommand: Bool = false) async {
        guard refreshID == nil, command == nil || afterCommand, !Task.isCancelled else { return }
        let id = UUID()
        refreshID = id
        defer { if refreshID == id { refreshID = nil } }
        do {
            let response = try await model.client.stationDownloadQueue(using: connection)
            guard refreshID == id, !Task.isCancelled else { return }
            jobs = response.jobs
            loadError = nil
        } catch is CancellationError {
            return
        } catch {
            guard refreshID == id, !Task.isCancelled else { return }
            if (error as? SoundsibleError) == .unauthorized { jobs = nil }
            loadError = error.localizedDescription
        }
    }

    private func run(_ action: JobCommand) async {
        defer { command = nil }
        do {
            let result = try await model.client.sendCommand(action.verb, CommandRequest(ref: action.ref), using: connection)
            try Task.checkCancellation()
            guard result.status == .done || result.status == .queued else {
                throw SoundsibleError.transport("The station did not confirm the change.")
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            commandError = error.localizedDescription
        }
        await refresh(afterCommand: true)
    }
}
