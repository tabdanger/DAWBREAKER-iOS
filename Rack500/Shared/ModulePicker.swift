// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import SwiftUI

// MARK: - The module list
//
// Every 500-series module in DAWBREAKER's effect catalog, in its browser folders, with the
// category colour each face's title strip uses. Search covers names, subtitles and tags
// (`EffectCatalog.search`, the DAW's own).

struct ModulePicker: View {
    @PaletteWatch() private var paletteWatch: ColorPalette
    @Environment(\.dismiss) private var dismiss
    let bay: Int
    let current: String?
    let pick: (String) -> Void
    @State private var text = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(EffectCategory.allCases, id: \.self) { category in
                    let modules = EffectCatalog.search(text, category: category)
                    if !modules.isEmpty {
                        Section {
                            ForEach(modules, id: \.typeID) { d in row(d) }
                        } header: {
                            HStack(spacing: 6) {
                                Rectangle().fill(ModuleFace500.tint(for: category)).frame(width: 4, height: 12)
                                Text(category.rawValue).font(Hardware.label(10)).kerning(1)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Hardware.popover)
            .searchable(text: $text, prompt: "Search modules")
            .navigationTitle("Bay \(bay + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func row(_ d: ProcessorDescriptor) -> some View {
        Button { pick(d.typeID) } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(ModuleFace500.tint(for: d.category)).frame(width: 6, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.displayName).font(.system(size: 14, weight: .bold, design: .monospaced)).foregroundStyle(Hardware.textPrimary)
                    Text(d.subtitle).font(.system(size: 11)).foregroundStyle(Hardware.textSecondary).lineLimit(1)
                }
                Spacer()
                if d.typeID == current {
                    Image(systemName: "checkmark").foregroundStyle(Hardware.accent)
                }
                if ApprovedFaces.layout(for: d.typeID) != nil {
                    Text("500").font(Hardware.label(8)).foregroundStyle(Hardware.amber)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Hardware.amber.opacity(0.6), lineWidth: 1))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Hardware.panel)
        .accessibilityLabel("\(d.displayName), \(d.subtitle)")
    }
}
