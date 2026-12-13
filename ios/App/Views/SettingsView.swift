import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(OfflineStore.self) private var offline

    @State private var confirmUnpair = false
    @State private var deviceName = DeviceIdentity.name
    @State private var release: ReleaseInfo?

    var body: some View {
        // `@Observable` models have no `$` of their own; `@Bindable` is what
        // hands a binding back for a two-way control.
        @Bindable var player = player

        Form {
            AppearanceSettingsSection()
            StationAutoplaySettingsSection()
            if let owner = model.discoverySettingsOwner {
                RecommendationSettingsSection(owner: owner)
                    .id(owner)
            }
            if model.capabilities.contains(.podcastCountrySettings), let owner = model.podcastDirectoryOwner {
                PodcastCountrySettingsSection(owner: owner)
                    .id(owner)
            }

            Section {
                if case let .paired(connection) = model.phase {
                    LabeledContent("Address", value: connection.baseURL.absoluteString)
                }
                Button("Unpair this device", role: .destructive) {
                    confirmUnpair = true
                }
            } header: {
                Text("Server")
            }

            if let owner = model.pairedDevicesOwner {
                Section {
                    NavigationLink(StationMessages.shell("settings.pairedDevices")) {
                        PairedDevicesView(owner: owner)
                            .id(owner)
                    }
                }
            }

            Section {
                TextField("This device", text: $deviceName)
                    .autocorrectionDisabled()
                    .onSubmit(saveDeviceName)
            } header: {
                Text("Device name")
            } footer: {
                Text(
                    """
                    How this phone is listed in your Soundsible's paired devices. \
                    iOS stopped telling apps what you called your phone, so it is \
                    worth setting if you pair more than one.
                    """
                )
            }

            Section {
                Slider(value: $player.crossfadeSeconds, in: 0...12, step: 1)
                LabeledContent(
                    "Crossfade",
                    value: player.crossfadeSeconds == 0
                        ? "Off"
                        : "\(Int(player.crossfadeSeconds)) s"
                )
            } header: {
                Text("Playback")
            } footer: {
                Text(
                    """
                    Tracks blend into each other over this long. The lock screen \
                    and the car switch to the incoming track halfway through the \
                    blend.
                    """
                )
            }

            if model.capabilities.contains(.downloadQueue) || model.downloaderPreferencesOwner != nil {
                Section("Station") {
                    if model.capabilities.contains(.downloadQueue),
                       case let .paired(connection) = model.phase {
                        NavigationLink("Station Downloads") {
                            StationDownloadsView(connection: connection)
                                .id(model.pairingGeneration)
                        }
                    }
                    if let owner = model.downloaderPreferencesOwner {
                        NavigationLink(StationMessages.shell("settings.downloads")) {
                            DownloaderPreferencesView(owner: owner)
                                .id(owner)
                        }
                    }
                }
            }

            Section {
                LabeledContent("Downloaded", value: Self.bytes(offline.usedBytes))
                Picker("Storage limit", selection: budgetBinding) {
                    Text("No limit").tag(Int64(0))
                    Text("1 GB").tag(Int64(1_000_000_000))
                    Text("4 GB").tag(Int64(4_000_000_000))
                    Text("16 GB").tag(Int64(16_000_000_000))
                }
                Button("Remove all downloads", role: .destructive) {
                    offline.removeEverything()
                }
            } header: {
                Text("Offline")
            } footer: {
                Text(
                    """
                    Anything you explicitly made available offline is kept even \
                    when the limit is reached; only music downloaded on the way \
                    past is evicted.
                    """
                )
            }

            Section {
                LabeledContent("Version", value: Self.appVersion)
                if let release, release.isNewer(than: Self.appVersion), let latest = release.latest {
                    if let notes = release.notesURL.flatMap(URL.init(string:)) {
                        Link("Soundsible \(latest) is available", destination: notes)
                    } else {
                        Text("Soundsible \(latest) is available")
                    }
                }
            } header: {
                Text("About")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear(perform: saveDeviceName)
        .task { release = try? await model.client.latestRelease() }
        .confirmationDialog(
            "Unpair this device?",
            isPresented: $confirmUnpair,
            titleVisibility: .visible
        ) {
            Button("Unpair", role: .destructive) {
                Task { await model.unpair() }
            }
        } message: {
            Text("Downloaded music stays on the phone until you remove it.")
        }
    }

    private func saveDeviceName() {
        guard deviceName != DeviceIdentity.name else { return }
        DeviceIdentity.name = deviceName
        player.announceDevice()
    }

    private var budgetBinding: Binding<Int64> {
        Binding(
            get: { offline.byteBudget ?? 0 },
            set: { offline.byteBudget = $0 == 0 ? nil : $0 }
        )
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}

private struct AppearanceSettingsSection: View {
    @AppStorage(AppearanceStorage.colorMode) private var colorMode = BuiltInColorMode.defaultMode
    @AppStorage(AppearanceStorage.accentSource) private var accentSource = AccentSource.builtInDefault

    var body: some View {
        Section(StationMessages.shell("settings.appearance")) {
            Picker(StationMessages.shell("settings.theme"), selection: $colorMode) {
                ForEach(BuiltInColorMode.allCases, id: \.self) { mode in
                    Text(StationMessages.shell(themeLabel(mode))).tag(mode)
                }
            }

            Toggle(StationMessages.shell("settings.accentSource"), isOn: Binding(
                get: { accentSource == .artwork },
                set: { accentSource = $0 ? .artwork : .fixed }
            ))
        }
    }

    private func themeLabel(_ mode: BuiltInColorMode) -> String {
        switch mode {
        case .system: "settings.themeSystem"
        case .light: "settings.themeLight"
        case .dark: "settings.themeDark"
        }
    }
}
