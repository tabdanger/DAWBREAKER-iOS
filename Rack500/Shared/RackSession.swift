// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import Combine
import Foundation

// MARK: - The rack's edit funnel
//
// Named `Session` on purpose: the 500-series faces come from DAWBREAKER unchanged, and they
// talk to `@EnvironmentObject var session: Session` through four calls: `live(instance:
// parameter:)`, `setParameter(instance:_:value:)`, `beginGesture()` / `endGesture(label:)`,
// and `engine.uiSnapshot?.slot(_:)` for the SCOPE's buffer. This class gives them exactly that
// API over the rack, so every knob, key, needle and spinning reel on a face works the same
// as in the DAW.
//
// Every change goes through here: the rack value, undo, the engine (`RackEngine.sync`), the
// host's parameter tree (AUv3, through `bridge`) and the small observable boxes views watch.
// Only structural changes (`structureVersion`) republish this object, so turning a knob
// redraws that knob, not every face in the rack.

/// The AUv3 listens here to keep the host's parameter tree, presets and saved state in step.
protocol RackHostBridge: AnyObject {
    /// Modules were added, removed, moved, swapped or the whole rack was replaced.
    func rackStructureChanged(_ rack: RackState)
    /// One value moved in the rack's own UI (the host records it as automation).
    func rackValueChanged(instance: UUID, parameter: ParameterID, value: Double)
}

/// Undo / redo for the rack. A small object of its own so the toolbar can watch it.
final class RackHistory: ObservableObject {
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var undoLabel = ""
    @Published private(set) var redoLabel = ""
    private var undoStack: [(RackState, String)] = []
    private var redoStack: [(RackState, String)] = []
    private let limit = 100

    func push(_ before: RackState, label: String) {
        undoStack.append((before, label))
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
        redoStack.removeAll()
        publish()
    }

    func undo(current: RackState) -> RackState? {
        guard let entry = undoStack.popLast() else { return nil }
        redoStack.append((current, entry.1))
        publish()
        return entry.0
    }

    func redo(current: RackState) -> RackState? {
        guard let entry = redoStack.popLast() else { return nil }
        undoStack.append((current, entry.1))
        publish()
        return entry.0
    }

    func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
        publish()
    }

    private func publish() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        undoLabel = undoStack.last?.1 ?? ""
        redoLabel = redoStack.last?.1 ?? ""
    }
}

final class Session: ObservableObject {
    /// The "instance" the rack's own controls (input trim, output level) belong to.
    static let rackInstance = UUID(uuidString: "D500D500-0000-4000-8000-000000000500")!
    static let inputID: ParameterID = "rack.input"
    static let outputID: ParameterID = "rack.output"
    static let inputSpec = ParameterSpec(id: inputID, label: "INPUT", minimum: RackState.gainRange.lowerBound,
                                         maximum: RackState.gainRange.upperBound, defaultValue: 0, unit: .decibels)
    static let outputSpec = ParameterSpec(id: outputID, label: "OUTPUT", minimum: RackState.gainRange.lowerBound,
                                          maximum: RackState.gainRange.upperBound, defaultValue: 0, unit: .decibels)
    static let dryWetSpec = ParameterSpec(id: ParameterLive.dryWetID, label: "DRY/WET", minimum: 0, maximum: 1, defaultValue: 1, unit: .percent)

    let engine: RackEngine
    let history = RackHistory()
    weak var bridge: RackHostBridge?
    /// Called after every change: the AUv3 keeps its thread-safe copy for the host, the
    /// standalone app saves the rack for next launch.
    private var changeObservers: [(RackState) -> Void] = []

    func onChange(_ observer: @escaping (RackState) -> Void) {
        changeObservers.append(observer)
    }

    /// Bumped on every structural change: views that lay out bays watch this.
    @Published private(set) var structureVersion = 0
    /// The rack as it is now. Read freely; change it only through the methods below.
    private(set) var rack: RackState

    private var lives: [Key: ParameterLive] = [:]
    private var gestureBefore: RackState?

    private struct Key: Hashable {
        let instance: UUID
        let parameter: ParameterID
    }

    init(engine: RackEngine, rack: RackState = RackState()) {
        self.engine = engine
        var r = rack
        r.normalize()
        self.rack = r
        engine.sync(to: r)
    }

    // MARK: - What the faces call

    func live(instance: UUID, parameter: ParameterID) -> ParameterLive {
        let key = Key(instance: instance, parameter: parameter)
        if let l = lives[key] { return l }
        let l = ParameterLive(value: currentValue(instance: instance, parameter: parameter))
        lives[key] = l
        return l
    }

    func setParameter(instance: UUID, _ id: ParameterID, value: Double) {
        guard let stored = write(instance: instance, id, value: value) else { return }
        bridge?.rackValueChanged(instance: instance, parameter: id, value: stored)
        changed()
    }

    func beginGesture() {
        if gestureBefore == nil { gestureBefore = rack }
    }

    func endGesture(label: String) {
        guard let before = gestureBefore else { return }
        gestureBefore = nil
        if before != rack { history.push(before, label: label) }
    }

    // MARK: - Values from the host (automation, host UI): no echo back to the host

    func applyFromHost(instance: UUID, _ id: ParameterID, value: Double) {
        guard write(instance: instance, id, value: value) != nil else { return }
        changed()
    }

    /// The host restored a song or picked a preset: replace the whole rack, no undo step.
    func replaceFromHost(_ state: RackState) {
        replace(with: state, label: nil, notifyBridge: false)
        history.clear()
    }

    // MARK: - Rack edits (each one undo step)

    func insert(typeID: String, at index: Int) {
        guard RackState.slotCountRange.contains(index), EffectCatalog.descriptor(for: typeID) != nil else { return }
        var next = rack
        next.slots[index] = RackSlotState(typeID: typeID)
        replace(with: next, label: "Insert \(EffectCatalog.descriptor(for: typeID)?.displayName ?? typeID)")
    }

    func remove(at index: Int) {
        guard RackState.slotCountRange.contains(index), let slot = rack.slots[index] else { return }
        var next = rack
        next.slots[index] = nil
        replace(with: next, label: "Remove \(slot.descriptor?.displayName ?? slot.typeID)")
    }

    /// Moves a module to another bay; whatever was there swaps into the old bay.
    func move(from: Int, to: Int) {
        guard RackState.slotCountRange.contains(from), RackState.slotCountRange.contains(to), from != to, rack.slots[from] != nil else { return }
        var next = rack
        next.slots.swapAt(from, to)
        replace(with: next, label: "Move Module")
    }

    func toggleBypass(at index: Int) {
        guard RackState.slotCountRange.contains(index), let slot = rack.slots[index] else { return }
        var next = rack
        next.slots[index]?.bypassed.toggle()
        replace(with: next, label: slot.bypassed ? "Module In" : "Bypass Module")
    }

    /// Every knob of one module back to its default (Dry/Wet included); the module stays.
    func resetModule(at index: Int) {
        guard RackState.slotCountRange.contains(index), let slot = rack.slots[index], let d = slot.descriptor else { return }
        var next = rack
        next.slots[index]?.parameters = d.defaults
        next.slots[index]?.dryWet = 1
        replace(with: next, label: "Reset \(d.displayName)")
    }

    func clearRack() {
        replace(with: RackState(), label: "Clear Rack")
    }

    func load(_ state: RackState, label: String) {
        replace(with: state, label: label)
    }

    func load(chain: FactoryChain) {
        replace(with: RackState(chain: chain), label: "Load \(chain.name)")
    }

    func undo() {
        guard let state = history.undo(current: rack) else { return }
        replace(with: state, label: nil)
    }

    func redo() {
        guard let state = history.redo(current: rack) else { return }
        replace(with: state, label: nil)
    }

    // MARK: - Internals

    private func currentValue(instance: UUID, parameter: ParameterID) -> Double {
        if instance == Session.rackInstance {
            return parameter == Session.outputID ? rack.outputDecibels : rack.inputDecibels
        }
        guard let i = rack.index(of: instance), let slot = rack.slots[i] else { return 0 }
        if parameter == ParameterLive.dryWetID { return slot.dryWet }
        if let spec = slot.descriptor?.spec(parameter) { return slot.value(spec) }
        return slot.parameters[parameter] ?? 0
    }

    /// Writes one value into the rack, the engine and its live box. Returns what was stored.
    @discardableResult
    private func write(instance: UUID, _ id: ParameterID, value: Double) -> Double? {
        var stored = value
        if instance == Session.rackInstance {
            if id == Session.inputID {
                stored = Session.inputSpec.clamped(value)
                rack.inputDecibels = stored
            } else if id == Session.outputID {
                stored = Session.outputSpec.clamped(value)
                rack.outputDecibels = stored
            } else { return nil }
        } else {
            guard let i = rack.index(of: instance), let slot = rack.slots[i] else { return nil }
            if id == ParameterLive.dryWetID {
                stored = min(max(value.isFinite ? value : 1, 0), 1)
                rack.slots[i]?.dryWet = stored
            } else {
                guard let spec = slot.descriptor?.spec(id) else { return nil }
                stored = spec.clamped(value)
                rack.slots[i]?.parameters[id] = stored
            }
        }
        engine.sync(to: rack)
        let key = Key(instance: instance, parameter: id)
        if let l = lives[key], l.value != stored { l.value = stored }
        return stored
    }

    private func replace(with state: RackState, label: String?, notifyBridge: Bool = true) {
        var next = state
        next.normalize()
        if let label, next != rack { history.push(rack, label: label) }
        rack = next
        engine.sync(to: next)
        // Every box a view holds follows the new rack; boxes of modules that left are dropped.
        for (key, l) in lives {
            if key.instance != Session.rackInstance, rack.index(of: key.instance) == nil {
                lives[key] = nil
                continue
            }
            let v = currentValue(instance: key.instance, parameter: key.parameter)
            if l.value != v { l.value = v }
        }
        structureVersion += 1
        if notifyBridge { bridge?.rackStructureChanged(rack) }
        changed()
    }

    private func changed() {
        for observer in changeObservers { observer(rack) }
    }
}

extension RackState {
    static let slotCountRange = 0..<RackState.slotCount
}
