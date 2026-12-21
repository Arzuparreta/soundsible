import SoundsibleDesign
import SwiftUI

/// Chooses and orders the tab bar's destinations: three to five, never
/// removing the last way back to the rest (see `TabBarPolicy`). Edits stay in
/// local draft state and commit cleanly when saved or dismissed so the live
/// `TabView` never rebuilds mid-edit.
struct TabBarSettingsView: View {
    @Environment(PreferencesStore.self) private var preferences
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draftTabs: [AppTabID]?

    private var activeDraft: [AppTabID] {
        draftTabs ?? preferences.primaryTabs
    }

    private var hasChanges: Bool {
        activeDraft != preferences.primaryTabs
    }

    var body: some View {
        TabBarSettingsContent(
            tabs: Binding(
                get: { activeDraft },
                set: { draftTabs = $0 }
            ),
            available: model.session.availableTabs
        )
        .toolbar {
            if hasChanges {
                ToolbarItem(placement: .confirmationAction) {
                    Button(StationMessages.shell("common.save")) {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .onAppear {
            if draftTabs == nil {
                draftTabs = preferences.primaryTabs
            }
        }
        .onDisappear {
            let pending = activeDraft
            guard pending != preferences.primaryTabs else { return }
            // Apply after the navigation pop completes so the live TabView never mutates mid-transition.
            Task { @MainActor in
                preferences.primaryTabs = pending
            }
        }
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
                    row(tab)
                        .deleteDisabled(!TabBarPolicy.canRemove(tab, from: bar))
                }
                .onMove { source, destination in
                    var reordered = bar
                    reordered.move(fromOffsets: source, toOffset: destination)
                    tabs = reordered + tabs.filter { !available.contains($0) }
                }
                .onDelete { offsets in
                    for tab in offsets.map({ bar[$0] }) where TabBarPolicy.canRemove(tab, from: bar) {
                        tabs.removeAll { $0 == tab }
                    }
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
