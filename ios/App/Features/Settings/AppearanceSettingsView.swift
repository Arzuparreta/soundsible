import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct AppearanceSettingsView: View {
    var body: some View {
        ScreenHost(make: AppearanceSettingsModel.init) { AppearanceSettingsViewContent(screen: $0) }
    }
}

private struct AppearanceSettingsViewContent: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme

    let screen: AppearanceSettingsModel

    private var preferences: PreferencesStore { app.preferences }

    var body: some View {
        @Bindable var prefs = app.preferences
        List {
            SettingsSection(
                StationMessages.shell("settings.appearance"),
                footer: StationMessages.shell("settings.accentArtworkHint")
            ) {
                Picker(StationMessages.shell("settings.theme"), selection: $prefs.themeMode) {
                    Text(StationMessages.shell("settings.themeSystem")).tag(ThemeColorMode.system)
                    Text(StationMessages.shell("settings.themeLight")).tag(ThemeColorMode.light)
                    Text(StationMessages.shell("settings.themeDark")).tag(ThemeColorMode.dark)
                    Text(StationMessages.shell("settings.themeCustom")).tag(ThemeColorMode.custom)
                }
                .settingsRowChrome()

                SettingsToggleRow(StationMessages.shell("settings.accentSource"), isOn: Binding(
                    get: { preferences.accentSource == .artwork },
                    set: { preferences.accentSource = $0 ? .artwork : .fixed }
                ))
            }

            if preferences.themeMode == .custom {
                customThemeSection
            }

            SettingsSection(
                StationMessages.shell("accessibility.title"),
                footer: StationMessages.shell("accessibility.highContrastNote")
            ) {
                SettingsToggleRow(StationMessages.shell("accessibility.size.compact"), isOn: $prefs.compactDensity)
                SettingsToggleRow(StationMessages.shell("accessibility.highContrast"), isOn: $prefs.highContrast)
                SettingsToggleRow(StationMessages.native("playback.reduceMotion"), isOn: $prefs.reduceMotion)
                SettingsToggleRow(StationMessages.native("playback.largerTapTargets"), isOn: $prefs.largerTapTargets)
            }

            // The bottom bar editor moves to its own screen; delete this
            // section when the "Tab bar" row opens it.
            AppearanceTabsSection(screen: screen)

            SettingsSection {
                SettingsActionRow(StationMessages.native("theme.reset"), role: .destructive) {
                    screen.resetDefaults()
                }
            }
        }
        .settingsScreen(StationMessages.shell("settings.appearance"))
        .task { screen.bind(app) }
    }

    @ViewBuilder
    private var customThemeSection: some View {
        @Bindable var form = screen
        let derivation = CustomThemeColor.deriveCustomColors(preferences.customSeeds, scheme: preferences.customScheme)
        SettingsSection(StationMessages.native("theme.studio"), footer: StationMessages.shell("settings.note.theme")) {
            hexColorRow(
                placeholder: "#172335",
                text: $form.canvasHexInput,
                color: screen.canvasColor,
                label: StationMessages.shell("settings.canvasColor"),
                onSubmit: screen.applyCanvasHex
            )
            hexColorRow(
                placeholder: "#78dcca",
                text: $form.accentHexInput,
                color: screen.accentColor,
                label: StationMessages.shell("settings.accentColor"),
                onSubmit: screen.applyAccentHex
            )

            Picker(StationMessages.shell("settings.customScheme"), selection: Binding(
                get: { preferences.customScheme },
                set: { preferences.customScheme = $0 }
            )) {
                Text(StationMessages.native("theme.schemeAuto")).tag(Optional<BuiltInColorScheme>.none)
                Text(StationMessages.native("theme.schemeLight")).tag(Optional<BuiltInColorScheme>.some(.light))
                Text(StationMessages.native("theme.schemeDark")).tag(Optional<BuiltInColorScheme>.some(.dark))
            }
            .pickerStyle(.segmented)
            .settingsRowChrome()

            if screen.hexValidationError {
                Text(StationMessages.shell("settings.colorInvalid"))
                    .themedFont(.caption, ink: .danger)
                    .settingsRowChrome()
            }

            previewCard(palette: derivation.palette)

            SettingsActionRow(StationMessages.shell("settings.resetColors")) {
                screen.resetCustomColors()
            }
        }
    }

    private func previewCard(palette: DesignTokens.Palette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(StationMessages.shell("settings.customColors"))
                    .font(theme.font(.title, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary.swiftUIColor)
                Spacer()
                Text(StationMessages.shell("common.play"))
                    .font(theme.font(.caption, weight: .semibold))
                    .foregroundStyle(palette.inkOnAccent.swiftUIColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(palette.accent.swiftUIColor, in: Capsule())
            }
            Text(StationMessages.shell("settings.blurb.appearance"))
                .font(theme.font(.caption))
                .foregroundStyle(palette.inkSecondary.swiftUIColor)
        }
        .padding(12)
        .background(palette.bgRaised.swiftUIColor, in: RoundedRectangle(cornerRadius: DesignTokens.radiusMd, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.radiusMd, style: .continuous)
                .strokeBorder(palette.hairline.swiftUIColor, lineWidth: 1)
        )
        .padding(.vertical, 4)
        .settingsRowChrome()
    }

    private func hexColorRow(
        placeholder: String,
        text: Binding<String>,
        color: Binding<Color>,
        label: String,
        onSubmit: @escaping () -> Void
    ) -> some View {
        HStack {
            TextField(placeholder, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(theme.font(.mono))
                .onSubmit(onSubmit)
            ColorPicker(label, selection: color, supportsOpacity: false)
                .labelsHidden()
                .accessibilityLabel(label)
        }
        .settingsRowChrome()
    }
}

/// The primary tabs of the bottom bar, in order. Temporary home of the editor.
struct AppearanceTabsSection: View {
    let screen: AppearanceSettingsModel
    @Environment(AppModel.self) private var app

    var body: some View {
        SettingsSection(StationMessages.native("tabs.customize")) {
            ForEach(app.preferences.primaryTabs) { tab in
                HStack {
                    Label(tab.title, systemImage: tab.systemImage)
                    Spacer()
                    if app.preferences.primaryTabs.count > 1 && tab != .home {
                        Button(role: .destructive) {
                            screen.removePrimaryTab(tab)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .settingsRowChrome()
            }
            .onMove { source, destination in screen.moveTabs(from: source, to: destination) }

            let unused = screen.unusedTabs
            if !unused.isEmpty && app.preferences.primaryTabs.count < 4 {
                ForEach(unused) { tab in
                    Button {
                        screen.addPrimaryTab(tab)
                    } label: {
                        Label(tab.title, systemImage: "plus.circle")
                    }
                    .settingsRowChrome()
                }
            }

            SettingsActionRow(StationMessages.native("tabs.reset")) {
                screen.resetTabs()
            }
        }
    }
}
