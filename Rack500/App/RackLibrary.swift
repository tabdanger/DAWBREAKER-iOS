// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import SwiftUI

// MARK: - Saved racks (standalone)
//
// A rack is a small JSON file (`RackState`) in Documents/Racks, visible in the Files app, so
// racks can be backed up, shared or moved to another iPad. In a DAW the host saves the rack
// with the song instead (AUv3 `fullState`), and host user presets work as usual.

enum RackLibrary {
    static var folder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("Racks", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func list() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return urls.filter { $0.pathExtension == RackFile.fileExtension }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func save(_ session: Session, name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let title = clean.isEmpty ? "Rack" : clean
        var state = session.rack
        state.name = title
        guard let data = try? state.encoded() else { return }
        let url = folder.appendingPathComponent(title).appendingPathExtension(RackFile.fileExtension)
        try? data.write(to: url, options: .atomic)
        if session.rack.name != title { session.load(state, label: "Rename Rack") }
    }

    static func load(_ url: URL) -> RackState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? RackState.decoded(from: data)
    }
}

struct RackLibrarySheet: View {
    let session: Session
    @Environment(\.dismiss) private var dismiss
    @State private var racks: [URL] = RackLibrary.list()

    var body: some View {
        NavigationStack {
            List {
                if racks.isEmpty {
                    Text("No saved racks yet. SAVE stores the rack you have now; CHAINS has DAWBREAKER's factory chains.")
                        .font(.system(size: 13)).foregroundStyle(Hardware.textSecondary)
                }
                ForEach(racks, id: \.self) { url in
                    Button {
                        if let state = RackLibrary.load(url) { session.load(state, label: "Open \(state.name)") }
                        dismiss()
                    } label: {
                        HStack {
                            Image(systemName: "rectangle.split.3x1").foregroundStyle(Hardware.amber)
                            Text(url.deletingPathExtension().lastPathComponent).foregroundStyle(Hardware.textPrimary)
                            Spacer()
                            if let state = RackLibrary.load(url) {
                                Text(state.slots.compactMap { $0?.descriptor?.displayName }.joined(separator: " · "))
                                    .font(Hardware.label(9)).foregroundStyle(Hardware.textSecondary).lineLimit(1)
                            }
                        }
                    }
                    .listRowBackground(Hardware.panel)
                }
                .onDelete { offsets in
                    for i in offsets { try? FileManager.default.removeItem(at: racks[i]) }
                    racks = RackLibrary.list()
                }
            }
            .scrollContentBackground(.hidden)
            .background(Hardware.popover)
            .navigationTitle("Racks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
