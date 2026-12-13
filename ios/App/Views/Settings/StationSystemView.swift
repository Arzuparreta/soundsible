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
    @State private var errorMessage: String?

    private var connection: ServerConnection? {
        guard case let .paired(station) = model.phase else { return nil }
        return station
    }

    var body: some View {
        Form {
            versionsSection
            updatesSection
            componentsSection

            if let errorMessage {
                Section {
                    NoticeBanner(tone: .danger, message: errorMessage)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
        }
        .navigationTitle(StationMessages.shell("settings.about"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .refreshable { await refresh() }
        .confirmationDialog(
            StationMessages.shell("components.deleteData", params: ["name": deleteComponentDataTarget?.name ?? ""]),
            isPresented: Binding(
                get: { deleteComponentDataTarget != nil },
                set: { if !$0 { deleteComponentDataTarget = nil } }
            ),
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
            LabeledContent(StationMessages.native("settings.appVersion"), value: SettingsView.appVersion)
            if case let .compatible(session) = model.phase.pairedSession(model.stationSession) {
                LabeledContent(StationMessages.native("settings.stationVersion"), value: session.engineVersion)
            }
            if let release, release.isNewer(than: SettingsView.appVersion), let latest = release.latest {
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
        guard let station = connection else { return }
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
        guard let station = connection else { return }
        checkingUpdates = true
        defer { checkingUpdates = false }
        do {
            try await stationSettings.checkUpdates(using: model.client, station: station)
            errorMessage = nil
        } catch {
            Log.network.error("Check station updates failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = StationMessages.shell("updates.checkFailed")
        }
    }

    private func applyUpdate() async {
        guard let station = connection else { return }
        applyingUpdate = true
        defer { applyingUpdate = false }
        do {
            _ = try await model.client.applyStationUpdate(using: station)
            await refresh()
        } catch {
            Log.network.error("Apply station update failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func install(_ component: StationComponentInfo) async {
        guard let station = connection else { return }
        busyComponentID = component.id
        defer { busyComponentID = nil }
        do {
            _ = try await model.client.installStationComponent(component.id, using: station)
            try await stationSettings.refreshComponents(using: model.client, station: station)
            await model.refreshSession()
        } catch {
            Log.network.error("Install component failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = StationMessages.shell("components.actionFailed")
        }
    }

    private func uninstall(_ component: StationComponentInfo) async {
        guard let station = connection else { return }
        busyComponentID = component.id
        defer { busyComponentID = nil }
        do {
            _ = try await model.client.uninstallStationComponent(component.id, using: station)
            try await stationSettings.refreshComponents(using: model.client, station: station)
            await model.refreshSession()
        } catch {
            Log.network.error("Uninstall component failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = StationMessages.shell("components.actionFailed")
        }
    }

    private func deleteComponentData(_ component: StationComponentInfo) async {
        guard let station = connection else { return }
        busyComponentID = component.id
        defer { busyComponentID = nil }
        do {
            _ = try await model.client.deleteStationComponentData(component.id, using: station)
            try await stationSettings.refreshComponents(using: model.client, station: station)
        } catch {
            Log.network.error("Delete component data failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = StationMessages.shell("components.actionFailed")
        }
    }
}

private extension AppModel.Phase {
    func pairedSession(_ session: StationSession?) -> StationSession? {
        guard case .paired = self else { return nil }
        return session
    }
}
