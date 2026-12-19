import Foundation
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

/// The look of the app: theme, accent, the custom colour seeds and what the
/// bottom bar shows. Everything is read from and written to `PreferencesStore`.
@MainActor
@Observable
final class AppearanceSettingsModel {
    var canvasHexInput = ""
    var accentHexInput = ""
    private(set) var hexValidationError = false

    private var preferences: PreferencesStore?
    private var session: StationSessionStore?

    func bind(_ app: AppModel) {
        preferences = app.preferences
        session = app.session
        syncHexInputs()
    }

    func syncHexInputs() {
        guard let preferences else { return }
        canvasHexInput = preferences.customSeeds.canvas
        accentHexInput = preferences.customSeeds.accent
        hexValidationError = false
    }

    func resetDefaults() {
        preferences?.resetAppearanceDefaults()
        syncHexInputs()
    }

    func resetCustomColors() {
        preferences?.customSeeds = .default
        preferences?.customScheme = nil
        syncHexInputs()
    }

    // MARK: - Custom colours

    func applyCanvasHex() {
        guard let preferences, let normalized = normalize(canvasHexInput) else { return }
        canvasHexInput = normalized
        preferences.customSeeds = CustomThemeSeeds(canvas: normalized, accent: preferences.customSeeds.accent)
    }

    func applyAccentHex() {
        guard let preferences, let normalized = normalize(accentHexInput) else { return }
        accentHexInput = normalized
        preferences.customSeeds = CustomThemeSeeds(canvas: preferences.customSeeds.canvas, accent: normalized)
    }

    private func normalize(_ input: String) -> String? {
        guard let normalized = CustomThemeColor.normalizeHex(input) else {
            hexValidationError = true
            return nil
        }
        hexValidationError = false
        return normalized
    }

    var canvasColor: Binding<Color> {
        Binding(
            get: { [self] in (SRGBColor(hex: preferences?.customSeeds.canvas ?? "") ?? SRGBColor(23, 35, 53)).swiftUIColor },
            set: { [self] color in
                guard let preferences, let hex = Self.hexString(from: color) else { return }
                preferences.customSeeds = CustomThemeSeeds(canvas: hex, accent: preferences.customSeeds.accent)
                canvasHexInput = hex
                hexValidationError = false
            }
        )
    }

    var accentColor: Binding<Color> {
        Binding(
            get: { [self] in (SRGBColor(hex: preferences?.customSeeds.accent ?? "") ?? SRGBColor(120, 220, 202)).swiftUIColor },
            set: { [self] color in
                guard let preferences, let hex = Self.hexString(from: color) else { return }
                preferences.customSeeds = CustomThemeSeeds(canvas: preferences.customSeeds.canvas, accent: hex)
                accentHexInput = hex
                hexValidationError = false
            }
        )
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

    // MARK: - Bottom bar

    var unusedTabs: [AppTabID] {
        guard let preferences, let session else { return [] }
        return AppTabID.allCases.filter {
            $0 != .settings && !preferences.primaryTabs.contains($0) && $0.isAvailable(in: session)
        }
    }

    func moveTabs(from source: IndexSet, to destination: Int) {
        guard let preferences else { return }
        var updated = preferences.primaryTabs
        updated.move(fromOffsets: source, toOffset: destination)
        preferences.primaryTabs = updated
    }

    func addPrimaryTab(_ tab: AppTabID) {
        guard let preferences, !preferences.primaryTabs.contains(tab), preferences.primaryTabs.count < 4 else { return }
        preferences.primaryTabs.append(tab)
    }

    func removePrimaryTab(_ tab: AppTabID) {
        guard let preferences, preferences.primaryTabs.count > 1 else { return }
        preferences.primaryTabs.removeAll { $0 == tab }
    }

    func resetTabs() {
        preferences?.primaryTabs = AppTabID.defaultPrimaryTabs
    }
}
