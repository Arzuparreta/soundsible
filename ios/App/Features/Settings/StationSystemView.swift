import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct StationSystemView: View {
    var body: some View {
        ScreenHost(make: StationSystemModel.init) { StationSystemViewContent(screen: $0) }
    }
}

private struct StationSystemViewContent: View {
    @Environment(AppModel.self) private var app

    let screen: StationSystemModel

    private var stationSettings: StationSettingsStore { app.stationSettings }

    var body: some View {
        @Bindable var form = screen
        List {
            versionsSection
            updatesSection
            componentsSection
            SettingsNoticeSection(notice: screen.runner.notice)
        }
        .settingsScreen(StationMessages.shell("settings.about"))
        .task {
            screen.bind(app)
            await screen.refresh()
        }
        .refreshable { await screen.refresh() }
        .confirmationDialog(
            StationMessages.shell("components.deleteData", params: ["name": screen.deleteComponentDataTarget?.name ?? ""]),
            isPresented: .isPresent($form.deleteComponentDataTarget),
            titleVisibility: .visible,
            presenting: screen.deleteComponentDataTarget
        ) { component in
            Button(StationMessages.shell("components.deleteData", params: ["name": component.name]), role: .destructive) {
                Task { await screen.deleteComponentData(component) }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: { component in
            Text(StationMessages.shell("components.deleteDataConfirm", params: ["name": component.name]))
        }
    }

    private var versionsSection: some View {
        SettingsSection(StationMessages.shell("settings.about"), footer: StationMessages.shell("settings.blurb.about")) {
            SettingsValueRow(StationMessages.native("settings.appVersion"), value: AppFormatters.appVersion)
            if case let .compatible(session) = app.session.pairedConnection != nil ? app.session.stationSession : nil {
                SettingsValueRow(StationMessages.native("settings.stationVersion"), value: session.engineVersion)
            }
            if let release = screen.release, release.isNewer(than: AppFormatters.appVersion), let latest = release.latest {
                let title = StationMessages.shell("updates.app", params: ["version": latest])
                if let notes = release.notesURL.flatMap(URL.init(string:)) {
                    Link(title, destination: notes)
                        .themedFont(.body, ink: .accent)
                        .settingsRowChrome()
                } else {
                    SettingsCaptionRow(title)
                }
            }
        }
    }

    private var updatesSection: some View {
        SettingsSection(StationMessages.shell("updates.title")) {
            if let updates = stationSettings.updatesStatus {
                SettingsTagRow(
                    title: StationMessages.shell("updates.title"),
                    tag: updates.available
                        ? StationMessages.shell("updates.available", params: ["version": updates.latest ?? ""])
                        : StationMessages.shell("updates.upToDate"),
                    tone: updates.available ? .accent : .success
                )

                if let notes = updates.notesUrl.flatMap(URL.init(string:)) {
                    Link(StationMessages.shell("updates.notes"), destination: notes)
                        .themedFont(.body, ink: .accent)
                        .settingsRowChrome()
                }

                if updates.available && updates.canApply {
                    SettingsActionRow(
                        screen.applyingUpdate ? StationMessages.shell("updates.installing") : StationMessages.shell("updates.install")
                    ) {
                        Task { await screen.applyUpdate() }
                    }
                    .disabled(screen.applyingUpdate || screen.checkingUpdates)
                } else if !updates.enabled, let reason = updates.reason {
                    SettingsCaptionRow(reason)
                }
            }

            SettingsActionRow(
                screen.checkingUpdates ? StationMessages.shell("updates.checking") : StationMessages.shell("updates.check")
            ) {
                Task { await screen.checkUpdates() }
            }
            .disabled(screen.checkingUpdates || screen.applyingUpdate)
        }
    }

    @ViewBuilder
    private var componentsSection: some View {
        if let componentsStatus = stationSettings.componentsStatus {
            SettingsSection(StationMessages.shell("components.title")) {
                ForEach(componentsStatus.components, id: \.id) { component in
                    componentRow(component)
                }
            }
        }
    }

    private func componentRow(_ component: StationComponentInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(component.name).themedFont(.title, weight: .semibold)
                Spacer()
                StatusTag(
                    StationMessages.shell(component.installed ? "components.installed" : "components.notInstalled"),
                    tone: component.installed ? .success : .neutral
                )
            }
            if !component.description.isEmpty {
                Text(component.description).themedFont(.caption, ink: .secondary)
            }
            if !component.required && component.canManage != false {
                HStack(spacing: 12) {
                    if component.installed {
                        Button(StationMessages.shell("components.uninstall", params: ["name": component.name]), role: .destructive) {
                            Task { await screen.uninstall(component) }
                        }
                    } else {
                        Button(StationMessages.shell("components.install", params: ["name": component.name])) {
                            Task { await screen.install(component) }
                        }
                    }
                    if component.hasData == true {
                        Button(StationMessages.shell("components.deleteData", params: ["name": component.name]), role: .destructive) {
                            screen.deleteComponentDataTarget = component
                        }
                    }
                }
                .themedFont(.label)
                .buttonStyle(.borderless)
                .disabled(screen.busyComponentID == component.id)
            }
        }
        .padding(.vertical, 2)
        .settingsRowChrome()
    }
}
