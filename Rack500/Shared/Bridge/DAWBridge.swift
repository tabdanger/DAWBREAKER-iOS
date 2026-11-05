// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import SwiftUI

// MARK: - Small stand-ins for DAWBREAKER types the reused code names
//
// The 500-series DSP, faces and controls are compiled into the rack straight from
// DAWBREAKER.swiftpm (Rack500/generate.py). A few of them mention a DAW type in passing:
// the factory chains build a DAW `Rack`, the palette installs the DAW's app-drawn menus,
// the module face has a MIDI FX initializer. The rack has no tracks, no menus and no MIDI FX,
// so those types are the minimum here that lets the reused files compile unchanged.
// `Session` and `DisplayClock` (the faces' two environment objects) are the rack's real ones:
// Shared/RackSession.swift and Shared/RackDisplayClock.swift.

/// The palette scene installs DAWBREAKER's app-drawn menus here; the rack uses system menus.
struct DAWMenuHost: ViewModifier {
    func body(content: Content) -> some View { content }
}

/// A checked menu item (AnalogKit's snap menu names it; the rack shows none).
struct MenuCheckedLabel: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Label(title, systemImage: "checkmark")
    }
}

/// `MidiProcessorDescriptor` (copied) makes one of these; the rack loads no MIDI FX.
protocol MidiProcessor: AnyObject {}

// MARK: Factory chains

/// What a factory chain slot is made from. The rack only loads internal modules.
enum PluginSource: Equatable {
    case internalModule(typeID: String)
}

enum PluginKind: String {
    case instrument = "INSTRUMENT"
    case midiEffect = "MIDI FX"
    case audioEffect = "AUDIO FX"
}

/// The DAW's stock plug-ins (Red Clip, Console E…) are separate apps and not in the rack.
/// A factory chain step that names one is skipped (`RackState.load(chain:)`).
struct StockDescriptorStub {
    let kind: PluginKind
}

enum StockCatalog {
    static func descriptor(for typeID: String) -> StockDescriptorStub? {
        switch typeID {
        case "danger.redclip", "danger.consolee": return StockDescriptorStub(kind: .audioEffect)
        default: return nil
        }
    }
}

/// One factory chain slot, as `FactoryChain.preset` builds it.
struct RackSlot {
    var source: PluginSource
    var parameters: ParameterValues
    var dryWet: Double = 1
    init(source: PluginSource, parameters: ParameterValues) {
        self.source = source
        self.parameters = parameters
    }
}

/// Eight bays, like the DAW's Efx Rack (and the rack's own eight slots).
struct Rack {
    static let slotCount = 8
    var slots: [RackSlot?] = Array(repeating: nil, count: Rack.slotCount)
}

struct ChainPreset {
    var name: String
    var slots: [RackSlot?]
    init(name: String, rack: Rack) {
        self.name = name
        self.slots = Array(rack.slots.prefix(Rack.slotCount))
    }
}
