import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

struct AppearanceSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(PreferencesStore.self) private var preferences

    @State private var canvasHexInput = ""
    @State private var accentHexInput = ""
    @State private var hexValidationError = false

    private static let customizableTabs: [AppTabID] = [
        .home, .discover, .library, .podcasts, .dj, .downloads, .search,
    ]

    var body: some View {
        @Bindable var prefs = preferences
        Form {
            Section {
                Picker(StationMessages.shell("settings.theme"), selection: $prefs.themeMode) {
                    Text(StationMessages.shell("settings.themeSystem")).tag(ThemeColorMode.system)
                    Text(StationMessages.shell("settings.themeLight")).tag(ThemeColorMode.light)
                    Text(StationMessages.shell("settings.themeDark")).tag(ThemeColorMode.dark)
                    Text(StationMessages.shell("settings.themeCustom")).tag(ThemeColorMode.custom)
                }

                Toggle(isOn: Binding(
                    get: { preferences.accentSource == .artwork },
                    set: { preferences.accentSource = $0 ? .artwork : .fixed }
                )) {
                    Text(StationMessages.shell("settings.accentSource"))
                }
            } header: {
                Text(StationMessages.shell("settings.appearance"))
            } footer: {
                Text(StationMessages.shell("settings.accentArtworkHint"))
            }

            if preferences.themeMode == .custom {
                customThemeSection
            }

            Section {
                Toggle(isOn: $prefs.compactDensity) {
                    Text(StationMessages.shell("accessibility.size.compact"))
                }
                Toggle(isOn: $prefs.highContrast) {
                    Text(StationMessages.shell("accessibility.highContrast"))
                }
                Toggle(isOn: $prefs.reduceMotion) {
                    Text(StationMessages.native("playback.reduceMotion"))
                }
                Toggle(isOn: $prefs.largerTapTargets) {
                    Text(StationMessages.native("playback.largerTapTargets"))
                }
            } header: {
                Text(StationMessages.shell("accessibility.title"))
            } footer: {
                Text(StationMessages.shell("accessibility.highContrastNote"))
            }

            navigationTabsSection

            Section {
                Button(StationMessages.native("theme.reset"), role: .destructive) {
                    preferences.resetAppearanceDefaults()
                    syncHexInputs()
                }
            }
        }
        .navigationTitle(StationMessages.shell("settings.appearance"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: syncHexInputs)
    }

    @ViewBuilder
    private var customThemeSection: some View {
        let derivation = CustomThemeColor.deriveCustomColors(
            preferences.customSeeds,
            scheme: preferences.customScheme
        )
        Section {
            HStack {
                TextField("#172335", text: $canvasHexInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    .onSubmit(applyCanvasHex)
                ColorPicker(
                    StationMessages.shell("settings.canvasColor"),
                    selection: canvasColorBinding,
                    supportsOpacity: false
                )
                .labelsHidden()
                .accessibilityLabel(StationMessages.shell("settings.canvasColor"))
            }

            HStack {
                TextField("#78dcca", text: $accentHexInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    .onSubmit(applyAccentHex)
                ColorPicker(
                    StationMessages.shell("settings.accentColor"),
                    selection: accentColorBinding,
                    supportsOpacity: false
                )
                .labelsHidden()
                .accessibilityLabel(StationMessages.shell("settings.accentColor"))
            }

            Picker(StationMessages.shell("settings.customScheme"), selection: customSchemeBinding) {
                Text(StationMessages.native("theme.schemeAuto")).tag(Optional<BuiltInColorScheme>.none)
                Text(StationMessages.native("theme.schemeLight")).tag(Optional<BuiltInColorScheme>.some(.light))
                Text(StationMessages.native("theme.schemeDark")).tag(Optional<BuiltInColorScheme>.some(.dark))
            }
            .pickerStyle(.segmented)

            if hexValidationError {
                Text(StationMessages.shell("settings.colorInvalid"))
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            previewCard(palette: derivation.palette)

            Button(StationMessages.shell("settings.resetColors")) {
                preferences.customSeeds = .default
                preferences.customScheme = nil
                syncHexInputs()
            }
        } header: {
            Text(StationMessages.native("theme.studio"))
        } footer: {
            Text(StationMessages.shell("settings.note.theme"))
        }
    }

    private func previewCard(palette: DesignTokens.Palette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(StationMessages.shell("settings.customColors"))
                    .font(.headline)
                    .foregroundStyle(palette.inkPrimary.swiftUIColor)
                Spacer()
                Text(StationMessages.shell("common.play"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.inkOnAccent.swiftUIColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(palette.accent.swiftUIColor, in: Capsule())
            }
            Text(StationMessages.shell("settings.blurb.appearance"))
                .font(.caption)
                .foregroundStyle(palette.inkSecondary.swiftUIColor)
        }
        .padding(12)
        .background(palette.bgRaised.swiftUIColor, in: RoundedRectangle(cornerRadius: DesignTokens.radiusMd, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.radiusMd, style: .continuous)
                .strokeBorder(palette.hairline.swiftUIColor, lineWidth: 1)
        )
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var navigationTabsSection: some View {
        Section {
            ForEach(preferences.primaryTabs) { tab in
                HStack {
                    Label(tabTitle(tab), systemImage: tabSymbol(tab))
                    Spacer()
                    if preferences.primaryTabs.count > 1 && tab != .home {
                        Button(role: .destructive) {
                            removePrimaryTab(tab)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            .onMove { source, destination in
                var updated = preferences.primaryTabs
                updated.move(fromOffsets: source, toOffset: destination)
                preferences.primaryTabs = updated
            }

            let unused = Self.customizableTabs.filter { !preferences.primaryTabs.contains($0) && tabIsAvailable($0) }
            if !unused.isEmpty && preferences.primaryTabs.count < 4 {
                ForEach(unused) { tab in
                    Button {
                        addPrimaryTab(tab)
                    } label: {
                        Label(tabTitle(tab), systemImage: "plus.circle")
                    }
                }
            }

            Button(StationMessages.native("tabs.reset")) {
                preferences.primaryTabs = AppTabID.defaultPrimaryTabs
            }
        } header: {
            Text(StationMessages.native("tabs.customize"))
        }
    }

    private func tabIsAvailable(_ tab: AppTabID) -> Bool {
        switch tab {
        case .home, .library, .settings: true
        case .discover: model.capabilities.contains(.discoveryPages)
        case .podcasts: model.podcastDirectoryOwner != nil
        case .dj: model.canUseDj
        case .downloads: model.capabilities.contains(.downloadQueue)
        case .search: model.searchHistoryOwner != nil
        }
    }

    private func addPrimaryTab(_ tab: AppTabID) {
        guard !preferences.primaryTabs.contains(tab), preferences.primaryTabs.count < 4 else { return }
        preferences.primaryTabs.append(tab)
    }

    private func removePrimaryTab(_ tab: AppTabID) {
        guard preferences.primaryTabs.count > 1 else { return }
        preferences.primaryTabs.removeAll { $0 == tab }
    }

    private func tabTitle(_ tab: AppTabID) -> String {
        switch tab {
        case .home: StationMessages.shell("nav.home")
        case .discover: StationMessages.native("nav.discover")
        case .library: StationMessages.shell("nav.library")
        case .podcasts: StationMessages.main("nav.podcasts")
        case .dj: StationMessages.native("nav.dj")
        case .downloads: StationMessages.native("nav.downloads")
        case .search: StationMessages.native("nav.search")
        case .settings: StationMessages.shell("settings.title")
        }
    }

    private func tabSymbol(_ tab: AppTabID) -> String {
        switch tab {
        case .home: "house"
        case .discover: "sparkles"
        case .library: "music.note.list"
        case .podcasts: "mic"
        case .dj: "waveform"
        case .downloads: "arrow.down.circle"
        case .search: "magnifyingglass"
        case .settings: "gearshape"
        }
    }

    private var canvasColorBinding: Binding<Color> {
        Binding(
            get: { (SRGBColor(hex: preferences.customSeeds.canvas) ?? SRGBColor(23, 35, 53)).swiftUIColor },
            set: { newColor in
                if let hex = Self.hexString(from: newColor) {
                    preferences.customSeeds = CustomThemeSeeds(canvas: hex, accent: preferences.customSeeds.accent)
                    canvasHexInput = hex
                    hexValidationError = false
                }
            }
        )
    }

    private var accentColorBinding: Binding<Color> {
        Binding(
            get: { (SRGBColor(hex: preferences.customSeeds.accent) ?? SRGBColor(120, 220, 202)).swiftUIColor },
            set: { newColor in
                if let hex = Self.hexString(from: newColor) {
                    preferences.customSeeds = CustomThemeSeeds(canvas: preferences.customSeeds.canvas, accent: hex)
                    accentHexInput = hex
                    hexValidationError = false
                }
            }
        )
    }

    private var customSchemeBinding: Binding<BuiltInColorScheme?> {
        Binding(
            get: { preferences.customScheme },
            set: { preferences.customScheme = $0 }
        )
    }

    private func applyCanvasHex() {
        guard let normalized = CustomThemeColor.normalizeHex(canvasHexInput) else {
            hexValidationError = true
            return
        }
        hexValidationError = false
        canvasHexInput = normalized
        preferences.customSeeds = CustomThemeSeeds(canvas: normalized, accent: preferences.customSeeds.accent)
    }

    private func applyAccentHex() {
        guard let normalized = CustomThemeColor.normalizeHex(accentHexInput) else {
            hexValidationError = true
            return
        }
        hexValidationError = false
        accentHexInput = normalized
        preferences.customSeeds = CustomThemeSeeds(canvas: preferences.customSeeds.canvas, accent: normalized)
    }

    private func syncHexInputs() {
        canvasHexInput = preferences.customSeeds.canvas
        accentHexInput = preferences.customSeeds.accent
        hexValidationError = false
    }

    private static func hexString(from color: Color) -> String? {
        let uiColor = UIColor(color)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return SRGBColor(
            Int((max(0, min(1, r)) * 255).rounded()),
            Int((max(0, min(1, g)) * 255).rounded()),
            Int((max(0, min(1, b)) * 255).rounded())
        ).hex
    }
}
