// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import Foundation

// MARK: - The rack, as a value
//
// Eight 500-series slots, an input trim and an output level. This is what the standalone app
// saves between launches, what a .rack500 file holds, and what the AUv3 hands its host as
// `fullState` (so a song in Logic, AUM or GarageBand reopens with the same rack). The engine
// is told about every change by `Session`; nothing here touches audio.

struct RackSlotState: Codable, Equatable, Identifiable {
    /// The module instance. Stable for the life of the slot, so a face, its meter and its
    /// engine node stay matched through moves.
    var id: UUID = UUID()
    /// `ProcessorDescriptor.typeID`, e.g. "danger.press".
    var typeID: String
    /// Values by parameter; a missing key is the module's default.
    var parameters: ParameterValues
    /// 0 … 1, the rack's Dry/Wet for this module (every module has one, like DAWBREAKER).
    var dryWet: Double = 1
    var bypassed = false

    init(typeID: String, parameters: ParameterValues? = nil) {
        self.typeID = typeID
        self.parameters = parameters ?? EffectCatalog.descriptor(for: typeID)?.defaults ?? [:]
    }

    var descriptor: ProcessorDescriptor? { EffectCatalog.descriptor(for: typeID) }

    func value(_ spec: ParameterSpec) -> Double { parameters.value(for: spec) }
}

struct RackState: Codable, Equatable {
    static let slotCount = 8
    static let formatVersion = 1

    var formatVersion = RackState.formatVersion
    var name = "Empty Rack"
    var slots: [RackSlotState?] = Array(repeating: nil, count: RackState.slotCount)
    /// Input trim before slot 1, dB.
    var inputDecibels: Double = 0
    /// Output level after slot 8, dB.
    var outputDecibels: Double = 0

    static let gainRange: ClosedRange<Double> = -24...24

    /// Every slot index in signal order, with its module (nil = empty bay).
    var bays: [(index: Int, slot: RackSlotState?)] { slots.indices.map { ($0, slots[$0]) } }

    func index(of instance: UUID) -> Int? {
        slots.firstIndex { $0?.id == instance }
    }

    /// Keeps a decoded or edited rack valid: exactly eight bays, known modules only, values
    /// clamped to each parameter's range, unique instance IDs.
    mutating func normalize() {
        if slots.count < RackState.slotCount { slots += Array(repeating: nil, count: RackState.slotCount - slots.count) }
        if slots.count > RackState.slotCount { slots = Array(slots.prefix(RackState.slotCount)) }
        var seen = Set<UUID>()
        for i in slots.indices {
            guard var s = slots[i], let d = s.descriptor else { slots[i] = nil; continue }
            if seen.contains(s.id) { s.id = UUID() }
            seen.insert(s.id)
            var values = ParameterValues()
            for spec in d.parameters { values[spec.id] = s.value(spec) }
            s.parameters = values
            s.dryWet = min(max(s.dryWet.isFinite ? s.dryWet : 1, 0), 1)
            slots[i] = s
        }
        inputDecibels = min(max(inputDecibels.isFinite ? inputDecibels : 0, RackState.gainRange.lowerBound), RackState.gainRange.upperBound)
        outputDecibels = min(max(outputDecibels.isFinite ? outputDecibels : 0, RackState.gainRange.lowerBound), RackState.gainRange.upperBound)
    }

    // MARK: Factory chains (DAWBREAKER's Catalog/FactoryChains.swift)

    /// A rack loaded with one of DAWBREAKER's factory chains. Steps that are separate
    /// Danger Audio apps (Red Clip) are left out; everything else keeps its values.
    init(chain: FactoryChain) {
        name = chain.name
        var bay = 0
        for step in chain.preset.slots {
            guard let step, case .internalModule(let typeID) = step.source,
                  EffectCatalog.descriptor(for: typeID) != nil, bay < RackState.slotCount else { continue }
            var s = RackSlotState(typeID: typeID, parameters: step.parameters)
            s.dryWet = step.dryWet
            slots[bay] = s
            bay += 1
        }
        normalize()
    }

    init() {}

    // MARK: Files

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    static func decoded(from data: Data) throws -> RackState {
        var state = try JSONDecoder().decode(RackState.self, from: data)
        state.normalize()
        return state
    }
}

/// The rack's file type for saved racks ("Vocal Chain.rack500").
enum RackFile {
    static let fileExtension = "rack500"
}
