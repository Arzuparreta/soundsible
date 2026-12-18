import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct StationSystemView: View {
    @Environment(AppModel.self) private var model
    @Environment(StationSettingsStore.self) private var stationSettings

    @State private var release: ReleaseInfo?
    @State private var checkingUpdates = false
    @State private var applyingUpdate = false
    @State private var busyComponentID: String?
    @State private var deleteComponentDataTarget: StationComponentInfo?
    @State private var runner = SettingsActionRunner()

    var body: some View {
        Form {
            versionsSection
            updatesSection
            componentsSection
            SettingsNoticeSection(notice: runner.notice)
        }
        .navigationTitle(StationMessages.shell("settings.about"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .refreshable { await refresh() }
        .confirmationDialog(
            StationMessages.shell("components.deleteData", params: ["name": deleteComponentDataTarget?.name ?? ""]),
            isPresented: .isPresent($deleteComponentDataTarget),
            titleVisibility: .visible,
            presenting: deleteComponentDataTarget
        ) { component in
            Button(StationMessages.shell("components.deleteData", params: ["name": component.name]), role: .destructive) {
                Task { await deleteComponentData(component) }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: { component in
            Text(StationMessages.shell("components.deleteDataConfirm", params: ["name": component.name]))
        }
    }

    private var versionsSection: some View {
        Section {
            LabeledContent(StationMessages.native("settings.appVersion"), value: AppFormatters.appVersion)
            if case let .compatible(session) = model.session.pairedConnection != nil ? model.session.stationSession : nil {
                LabeledContent(StationMessages.native("settings.stationVersion"), value: session.engineVersion)
            }
            if let release, release.isNewer(than: AppFormatters.appVersion), let latest = release.latest {
                if let notes = release.notesURL.flatMap(URL.init(string:)) {
                    Link(StationMessages.shell("updates.app", params: ["version": latest]), destination: notes)
                } else {
                    Text(StationMessages.shell("updates.app", params: ["version": latest]))
                }
            }
        } header: {
            Text(StationMessages.shell("settings.about"))
        } footer: {
            Text(StationMessages.shell("settings.blurb.about"))
        }
    }

    @ViewBuilder
    private var updatesSection: some View {
        Section {
            if let updates = stationSettings.updatesStatus {
                HStack {
                    Text(StationMessages.shell("updates.title"))
                    Spacer()
                    StatusTag(
                        updates.available
                            ? StationMessages.shell("updates.available", params: ["version": updates.latest ?? ""])
                            : StationMessages.shell("updates.upToDate"),
                        tone: updates.available ? .accent : .success
                    )
                }

                if let notes = updates.notesUrl.flatMap(URL.init(string:)) {
                    Link(StationMessages.shell("updates.notes"), destination: notes)
                }

                if updates.available && updates.canApply {
                    Button(applyingUpdate ? StationMessages.shell("updates.installing") : StationMessages.shell("updates.install")) {
                        Task { await applyUpdate() }
                    }
                    .disabled(applyingUpdate || checkingUpdates)
                } else if !updates.enabled, let reason = updates.reason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button(checkingUpdates ? StationMessages.shell("updates.checking") : StationMessages.shell("updates.check")) {
                Task { await checkUpdates() }
            }
            .disabled(checkingUpdates || applyingUpdate)
        } header: {
            Text(StationMessages.shell("updates.title"))
        }
    }

    @ViewBuilder
    private var componentsSection: some View {
        if let componentsStatus = stationSettings.componentsStatus {
            Section {
                ForEach(componentsStatus.components, id: \.id) { component in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(component.name)
                                .font(.headline)
                            Spacer()
                            StatusTag(
                                StationMessages.shell(component.installed ? "components.installed" : "components.notInstalled"),
                                tone: component.installed ? .success : .neutral
                            )
                        }
                        if !component.description.isEmpty {
                            Text(component.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !component.required && component.canManage != false {
                            HStack(spacing: 12) {
                                if component.installed {
                                    Button(StationMessages.shell("components.uninstall", params: ["name": component.name]), role: .destructive) {
                                        Task { await uninstall(component) }
                                    }
                                } else {
                                    Button(StationMessages.shell("components.install", params: ["name": component.name])) {
                                        Task { await install(component) }
                                    }
                                }
                                if component.hasData == true {
                                    Button(StationMessages.shell("components.deleteData", params: ["name": component.name]), role: .destructive) {
                                        deleteComponentDataTarget = component
                                    }
                                }
                            }
                            .font(.subheadline)
                            .buttonStyle(.borderless)
                            .disabled(busyComponentID == component.id)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text(StationMessages.shell("components.title"))
            }
        }
    }

    private func refresh() async {
        release = try? await model.client.latestRelease()
        guard let station = model.session.pairedConnection else { return }
        async let u: Void = loadUpdates(using: station)
        async let c: Void = loadComponents(using: station)
        _ = await (u, c)
    }

    private func loadUpdates(using station: ServerConnection) async {
        do {
            try await stationSettings.refreshUpdates(using: model.client, station: station)
        } catch {
            Log.network.debug("Station updates load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func loadComponents(using station: ServerConnection) async {
        do {
            try await stationSettings.refreshComponents(using: model.client, station: station)
        } catch {
            Log.network.debug("Station components load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func checkUpdates() async {
        guard let station = model.session.pairedConnection else { return }
        checkingUpdates = true
        defer { checkingUpdates = false }
        await runner.perform(
            logLabel: "Check station updates",
            failureMessage: StationMessages.shell("updates.checkFailed")
        ) {
            try await stationSettings.checkUpdates(using: model.client, station: station)
        }
    }

    private func applyUpdate() async {
        guard let station = model.session.pairedConnection else { return }
        applyingUpdate = true
        defer { applyingUpdate = false }
        let succeeded = await runner.perform(logLabel: "Apply station update") {
            _ = try await model.client.applyStationUpdate(using: station)
        }
        if succeeded {
            await refresh()
        }
    }

    private func install(_ component: StationComponentInfo) async {
        await performComponentAction(component, logLabel: "Install component", refreshSession: true) { station in
            _ = try await model.client.installStationComponent(component.id, using: station)
        }
    }

    private func uninstall(_ component: StationComponentInfo) async {
        await performComponentAction(component, logLabel: "Uninstall component", refreshSession: true) { station in
            _ = try await model.client.uninstallStationComponent(component.id, using: station)
        }
    }

    private func deleteComponentData(_ component: StationComponentInfo) async {
        await performComponentAction(component, logLabel: "Delete component data") { station in
            _ = try await model.client.deleteStationComponentData(component.id, using: station)
        }
    }

    private func performComponentAction(
        _ component: StationComponentInfo,
        logLabel: String,
        refreshSession: Bool = false,
        action: @MainActor (ServerConnection) async throws -> Void
    ) async {
        guard let station = model.session.pairedConnection else { return }
        busyComponentID = component.id
        defer { busyComponentID = nil }
        await runner.perform(
            logLabel: logLabel,
            failureMessage: StationMessages.shell("components.actionFailed")
        ) {
            try await action(station)
            try await stationSettings.refreshComponents(using: model.client, station: station)
            if refreshSession {
                await model.refreshSession()
            }
        }
    }
}
