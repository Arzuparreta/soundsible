import SoundsibleDesign
import SwiftUI

/// Chooses and orders the tab bar's destinations: three to five, never
/// removing the last way back to the rest (see `TabBarPolicy`). Every change
/// applies at once, as on the web: there is nothing to save, only the reset
/// to the default bar. Reads and writes `PreferencesStore.primaryTabs`;
/// destinations that are not in the bar stay reachable from Library and
/// Settings.
struct TabBarSettingsView: View {
    @Environment(PreferencesStore.self) private var preferences
    @Environment(AppModel.self) private var model

    var body: some View {
        TabBarSettingsContent(
            tabs: Binding(
                get: { preferences.primaryTabs },
                set: { preferences.primaryTabs = $0 }
            ),
            available: model.session.availableTabs
        )
    }
}

/// The list, driven by a binding so a snapshot can render it without the app's stores.
struct TabBarSettingsContent: View {
    @Binding var tabs: [AppTabID]
    let available: [AppTabID]

    @Environment(\.theme) private var theme

    private var bar: [AppTabID] {
        tabs.filter(available.contains)
    }

    private var others: [AppTabID] {
        available.filter { !tabs.contains($0) }
    }

    var body: some View {
        List {
            Section {
                ForEach(bar) { tab in
                    barRow(tab)
                        // Ids per section: a destination moving between the
                        // sections is a new row, not the old one carried over
                        // without its remove button and drag handle.
                        .id("bar-\(tab.rawValue)")
                }
                .onMove { source, destination in
                    var reordered = bar
                    reordered.move(fromOffsets: source, toOffset: destination)
                    tabs = reordered + tabs.filter { !available.contains($0) }
                }
            }

            if !others.isEmpty {
                Section {
                    ForEach(others) { tab in
                        Button {
                            guard TabBarPolicy.canAdd(to: bar) else { return }
                            tabs.append(tab)
                        } label: {
                            HStack(spacing: theme.density.spaceMd) {
                                IconView(.plus, size: theme.density.iconSm)
                                    .foregroundStyle(theme.accentColor)
                                    .frame(width: theme.density.iconLg)
                                Text(tab.title)
                                    .font(theme.font(.body))
                                    .foregroundStyle(theme.palette.inkPrimary.swiftUIColor)
                                Spacer(minLength: 0)
                            }
                            .frame(minHeight: theme.density.controlH)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!TabBarPolicy.canAdd(to: bar))
                        .listRowBackground(theme.palette.bgRaised.swiftUIColor)
                        .id("other-\(tab.rawValue)")
                    }
                }
            }

            Section {
                Button {
                    tabs = TabBarPolicy.defaults
                } label: {
                    Text(StationMessages.native("tabs.reset"))
                        .font(theme.font(.body, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                        .frame(minHeight: theme.density.controlH)
                }
                .listRowBackground(theme.palette.bgRaised.swiftUIColor)
            }
        }
        .scrollContentBackground(.hidden)
        .listRowSeparatorTint(theme.palette.hairline.swiftUIColor)
        .soundsibleCanvas()
        .environment(\.editMode, .constant(.active))
        .navigationTitle(StationMessages.native("tabs.customize"))
        .navigationBarTitleDisplayMode(.inline)
    }

    /// A destination in the bar: one tap removes it, as the web's ×, instead
    /// of the system's two-step delete; the drag handle reorders it.
    private func barRow(_ tab: AppTabID) -> some View {
        let removable = TabBarPolicy.canRemove(tab, from: bar)
        return HStack(spacing: theme.density.spaceSm) {
            Button {
                guard TabBarPolicy.canRemove(tab, from: bar) else { return }
                tabs.removeAll { $0 == tab }
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(removable
                        ? theme.palette.danger.swiftUIColor
                        : theme.palette.inkTertiary.swiftUIColor)
                    .frame(width: 28, height: theme.density.controlH)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!removable)
            .accessibilityLabel(StationMessages.main("nav.removeDestination", params: ["name": tab.title]))
            row(tab)
        }
        .listRowBackground(theme.palette.bgRaised.swiftUIColor)
        .deleteDisabled(true)
    }

    private func row(_ tab: AppTabID) -> some View {
        HStack(spacing: theme.density.spaceMd) {
            TabGlyphView(glyph: tab.glyph)
                .foregroundStyle(theme.palette.inkSecondary.swiftUIColor)
                .frame(width: theme.density.iconLg)
            Text(tab.title)
                .font(theme.font(.body))
                .foregroundStyle(theme.palette.inkPrimary.swiftUIColor)
            Spacer(minLength: 0)
        }
        .frame(minHeight: theme.density.controlH)
        .listRowBackground(theme.palette.bgRaised.swiftUIColor)
    }
}
