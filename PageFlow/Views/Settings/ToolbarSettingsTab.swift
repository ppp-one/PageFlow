//
//  ToolbarSettingsTab.swift
//  PageFlow
//
//  Settings pane for the toolbar: which buttons it has, their order, and its size.
//

import SwiftUI

struct ToolbarSettingsTab: View {
    @State private var settingsManager = SettingsManager.shared

    private var toolbarScaleBinding: Binding<Double> {
        Binding(
            get: { settingsManager.toolbarScale },
            set: { settingsManager.toolbarScale = SettingsManager.clampedToolbarScale($0) }
        )
    }

    var body: some View {
        @Bindable var settings = settingsManager
        let layout = settings.toolbarLayout

        Form {
            Section {
                if layout.visible.isEmpty {
                    Text("The toolbar is empty.")
                        .foregroundStyle(.secondary)
                }
                ForEach(layout.visible) { item in
                    ToolbarItemRow(item: item) {
                        rowButton("chevron.up", "Move \(item.title) Up", enabled: layout.canMove(item, by: -1)) {
                            settingsManager.toolbarLayout.move(item, by: -1)
                        }
                        rowButton("chevron.down", "Move \(item.title) Down", enabled: layout.canMove(item, by: 1)) {
                            settingsManager.toolbarLayout.move(item, by: 1)
                        }
                        rowButton("minus.circle", "Remove \(item.title)", tint: .red) {
                            settingsManager.toolbarLayout.remove(item)
                        }
                    }
                }
                .onMove { source, destination in
                    settingsManager.toolbarLayout.move(fromOffsets: source, toOffset: destination)
                }
            } header: {
                Text("In the Toolbar")
            } footer: {
                Text("The top row is the left end of the toolbar. One list serves PDFs, books and notes; "
                    + "each toolbar leaves out the buttons its document type does not have.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !layout.hidden.isEmpty {
                Section {
                    ForEach(layout.hidden) { item in
                        ToolbarItemRow(item: item) {
                            rowButton("plus.circle", "Add \(item.title)", tint: .accentColor) {
                                settingsManager.toolbarLayout.add(item)
                            }
                        }
                    }
                } header: {
                    Text("More Buttons")
                } footer: {
                    Text("A button that is not in the toolbar keeps its menu command and its keyboard shortcut.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button("Reset Toolbar Buttons") {
                    settingsManager.resetToolbarLayout()
                }
                .disabled(layout == .standard)
            }

            Section("Appearance") {
                Slider(value: toolbarScaleBinding, in: SettingsManager.toolbarScaleRange) {
                    HStack(spacing: DesignTokens.spacingXS) {
                        Text("Size")
                        Text("\(Int(round(settings.toolbarScale * 100)))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                if abs(settings.toolbarScale - SettingsManager.defaultToolbarScale) >= 0.001 {
                    Button("Reset Size") {
                        settingsManager.resetToolbarScale()
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                Toggle("Show button tooltips", isOn: $settings.showTooltips)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func rowButton(_ icon: String, _ label: String, enabled: Bool = true, tint: Color = .secondary,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .foregroundStyle(enabled ? tint : Color.secondary.opacity(0.35))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A button's symbol and name, the document types it is limited to, and the row's controls.
private struct ToolbarItemRow<Controls: View>: View {
    let item: ToolbarItemID
    @ViewBuilder var controls: Controls

    var body: some View {
        HStack(spacing: DesignTokens.spacingSM) {
            Image(systemName: item.systemImage)
                .frame(width: 22)
                .foregroundStyle(.secondary)
            Text(item.title)
            if let kinds = item.kindsSummary {
                Text(kinds)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            controls
        }
    }
}
