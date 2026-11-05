// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import Foundation

// MARK: - The rack's realtime engine
//
// The same rules as DAWBREAKER's engine (DAWBREAKER.swiftpm/CODE_GUIDE.md), on a smaller
// graph: input trim → slot 1 … slot 8 → output level, stereo, in place.
//
// - The audio thread never waits. It only `tryLock`s; if the main thread holds a lock it
//   carries on with what it has and picks the change up next block.
// - Structure vs. value. Adding, removing or moving a module builds a new `Snapshot` (the
//   audio thread's whole world) and hands it over. A knob, a Dry/Wet or a bypass is a
//   mailbox message. A node the audio thread may be using is never touched from the main
//   thread.
// - Nodes are kept by instance ID, so a moved module keeps its reverb tail and two PRESS
//   modules stay separate. Each slot is DAWBREAKER's own `SlotNode` (dry delay for latency,
//   linear / equal-power Dry/Wet, click-free bypass).
// - Meters show measurements: peaks are maxima since the screen last read them.
// - Old snapshots are released on the main thread, never on the audio thread.
//
// The AUv3 calls `render` from its render block; the standalone app hosts that same AUv3
// in-process, so both run exactly this code.

/// The clock the synced modules and the faces follow for one render call.
struct RackTransport {
    var playing = false
    var tempo: Double = 120
    /// Quarter notes from the song start at the first frame of the call (host musical context).
    var beat: Double = 0
    var beatsPerBar: Double = 4
    /// True when the values came from the host; false = the rack keeps its own clock.
    var fromHost = false
}

/// One loaded module plus what the audio thread needs to address its parameters by index.
final class RackNode {
    let node: SlotNode
    let typeID: String
    let parameterIDs: [ParameterID]
    let specs: [ParameterSpec]
    var instanceID: UUID { node.instanceID }
    var processor: AudioProcessor { node.processor }

    init(node: SlotNode, typeID: String, specs: [ParameterSpec]) {
        self.node = node
        self.typeID = typeID
        self.specs = specs
        self.parameterIDs = specs.map { $0.id }
    }
}

/// What the screen copies out of the engine each display tick.
struct RackTelemetryFrame {
    var input = ChannelTelemetry()
    var output = ChannelTelemetry()
    var modules: [(UUID, ModuleTelemetry)] = []
    var transport = TransportTelemetry()
}

final class RackEngine {
    static let slotCount = RackState.slotCount

    /// The audio thread's world: one node (or an empty bay) per slot, in signal order.
    final class Snapshot {
        let nodes: [RackNode?]
        let maximumFrames: Int

        init(nodes: [RackNode?], maximumFrames: Int) {
            self.nodes = nodes
            self.maximumFrames = maximumFrames
        }

        /// The module with this instance ID (faces read the SCOPE's buffer through this).
        func slot(_ instanceID: UUID) -> SlotNode? {
            for n in nodes { if let n, n.instanceID == instanceID { return n.node } }
            return nil
        }

        func node(_ instanceID: UUID) -> RackNode? {
            for n in nodes { if let n, n.instanceID == instanceID { return n } }
            return nil
        }
    }

    // MARK: Main thread

    private(set) var sampleRate: Double = 48000
    private(set) var maximumFrames: Int = 1024
    /// The last snapshot built (main thread). Faces read module buffers through it.
    private(set) var uiSnapshot: Snapshot?
    /// The rack the engine is currently playing (main-thread mirror of what was sent).
    private(set) var applied = RackState()
    private var nodes: [UUID: RackNode] = [:]

    /// The clock synced modules read (`ModuleClock.host`, DAWBREAKER's TimeModules.swift).
    let hostClock = HostClockBox()

    /// The standalone app's transport (no host clock): written on the main thread, read on
    /// the audio thread as whole words, like `HostClockBox`.
    var ownClockPlaying = false
    var ownClockTempo: Double = 120

    // MARK: Hand-over (snapshot)

    private let handoverLock = RealtimeLock()
    private var pending: Snapshot?
    /// Snapshots the audio thread has let go of, waiting for the main thread to release them.
    /// Fixed size; the audio thread only fills empty places and so never frees anything.
    private var retired: [Snapshot?] = Array(repeating: nil, count: 16)

    // MARK: Mailbox (values)

    private struct Message {
        enum Kind: UInt8 { case parameter, dryWet, bypass, inputGain, outputGain, reset }
        var kind: Kind
        var index: Int32
        var value: Double
        var instance: UUID
    }

    private let mailboxLock = RealtimeLock()
    private static let mailboxCapacity = 4096
    private let mailbox: UnsafeMutablePointer<Message>
    private var mailboxHead = 0
    private var mailboxCount = 0

    // MARK: Host automation read-back (audio thread → screen)

    private let hostValuesLock = RealtimeLock()
    private static let hostValuesCapacity = 512
    private let hostValues: UnsafeMutablePointer<(UInt64, Double)>
    private var hostValuesHead = 0
    private var hostValuesCount = 0

    // MARK: Audio thread only

    private var audioSnapshot: Snapshot
    private var inputGain = SmoothedValue(1)
    private var outputGain = SmoothedValue(1)
    private var accIn = ChannelTelemetry()
    private var accOut = ChannelTelemetry()
    private var ownPositionFrames: Int64 = 0
    /// Copies made on the main thread, so the audio thread never runs a lazy global initializer.
    private let inputSpec = Session.inputSpec
    private let outputSpec = Session.outputSpec
    private var lastTransport = TransportTelemetry()

    // MARK: Telemetry (guarded by telemetryLock)

    private let telemetryLock = RealtimeLock()
    private var pubIn = ChannelTelemetry()
    private var pubOut = ChannelTelemetry()
    private let pubModules: UnsafeMutablePointer<ModuleTelemetry>
    private let pubIDs: UnsafeMutablePointer<UUID>
    private var pubTransport = TransportTelemetry()
    private var pubFresh = false
    private static let noInstance = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    init() {
        mailbox = .allocate(capacity: RackEngine.mailboxCapacity)
        mailbox.initialize(repeating: Message(kind: .reset, index: 0, value: 0, instance: RackEngine.noInstance), count: RackEngine.mailboxCapacity)
        pubModules = .allocate(capacity: RackEngine.slotCount)
        pubModules.initialize(repeating: ModuleTelemetry(), count: RackEngine.slotCount)
        pubIDs = .allocate(capacity: RackEngine.slotCount)
        pubIDs.initialize(repeating: RackEngine.noInstance, count: RackEngine.slotCount)
        hostValues = .allocate(capacity: RackEngine.hostValuesCapacity)
        hostValues.initialize(repeating: (0, 0), count: RackEngine.hostValuesCapacity)
        audioSnapshot = Snapshot(nodes: Array(repeating: nil, count: RackEngine.slotCount), maximumFrames: 1024)
        uiSnapshot = audioSnapshot
        inputGain.configure(smoothingSeconds: 0.02, sampleRate: sampleRate)
        outputGain.configure(smoothingSeconds: 0.02, sampleRate: sampleRate)
        ModuleClock.host = hostClock
    }

    deinit {
        mailbox.deinitialize(count: RackEngine.mailboxCapacity)
        mailbox.deallocate()
        pubModules.deinitialize(count: RackEngine.slotCount)
        pubModules.deallocate()
        pubIDs.deinitialize(count: RackEngine.slotCount)
        pubIDs.deallocate()
        hostValues.deinitialize(count: RackEngine.hostValuesCapacity)
        hostValues.deallocate()
    }

    // MARK: - Main thread API

    /// Before rendering starts, and whenever the sample rate or the largest block changes
    /// (the AUv3's allocateRenderResources). Every module is rebuilt and prepared fresh.
    func configure(sampleRate: Double, maximumFrames: Int) {
        self.sampleRate = sampleRate > 0 ? sampleRate : 48000
        self.maximumFrames = max(64, maximumFrames)
        hostClock.sampleRate = self.sampleRate
        ModuleClock.host = hostClock     // the synced modules follow the rack that is about to play
        // Render is stopped while the host reconfigures, so the audio-thread state can be
        // set here. Messages queued while nothing rendered are superseded by the rebuild.
        inputGain.configure(smoothingSeconds: 0.02, sampleRate: self.sampleRate)
        outputGain.configure(smoothingSeconds: 0.02, sampleRate: self.sampleRate)
        mailboxLock.withLock { mailboxHead = 0; mailboxCount = 0 }
        nodes.removeAll()
        let state = applied
        applied = RackState()
        sync(to: state, forceRebuild: true)
    }

    /// Makes the engine play `state`. A structural difference (a module added, removed,
    /// moved or swapped) builds a new snapshot; value differences go through the mailbox.
    func sync(to state: RackState, forceRebuild: Bool = false) {
        let structureChanged = forceRebuild || zip(state.slots, applied.slots).contains { a, b in
            a?.id != b?.id || a?.typeID != b?.typeID
        }
        if structureChanged {
            var built: [RackNode?] = []
            var keep: [UUID: RackNode] = [:]
            for slot in state.slots {
                guard let slot else { built.append(nil); continue }
                if let existing = nodes[slot.id], existing.typeID == slot.typeID {
                    built.append(existing)
                    keep[slot.id] = existing
                } else if let fresh = makeNode(slot) {
                    built.append(fresh)
                    keep[slot.id] = fresh
                } else {
                    built.append(nil)
                }
            }
            nodes = keep
            let snapshot = Snapshot(nodes: built, maximumFrames: maximumFrames)
            uiSnapshot = snapshot
            handoverLock.withLock { pending = snapshot }
        }
        // Values: only what changed, for nodes that were already playing (a fresh node was
        // built with its values).
        for slot in state.slots {
            guard let slot, let old = applied.slots.compactMap({ $0 }).first(where: { $0.id == slot.id }),
                  old.typeID == slot.typeID, let node = nodes[slot.id] else { continue }
            for (i, id) in node.parameterIDs.enumerated() {
                let new = slot.parameters[id], before = old.parameters[id]
                if let new, new != before { post(.init(kind: .parameter, index: Int32(i), value: new, instance: slot.id)) }
            }
            if slot.dryWet != old.dryWet { post(.init(kind: .dryWet, index: 0, value: slot.dryWet, instance: slot.id)) }
            if slot.bypassed != old.bypassed { post(.init(kind: .bypass, index: 0, value: slot.bypassed ? 1 : 0, instance: slot.id)) }
        }
        if state.inputDecibels != applied.inputDecibels || forceRebuild {
            post(.init(kind: .inputGain, index: 0, value: Gain.linear(fromDecibels: state.inputDecibels), instance: RackEngine.noInstance))
        }
        if state.outputDecibels != applied.outputDecibels || forceRebuild {
            post(.init(kind: .outputGain, index: 0, value: Gain.linear(fromDecibels: state.outputDecibels), instance: RackEngine.noInstance))
        }
        applied = state
        drainRetired()
    }

    /// A single parameter, straight to the node (the AUv3's parameter observer uses this
    /// for host automation; `sync` covers everything the rack's own UI does).
    func setParameter(instance: UUID, index: Int, value: Double) {
        post(.init(kind: .parameter, index: Int32(index), value: value, instance: instance))
    }

    /// Clear delay lines and envelopes (after a seek or a new file), keeping every setting.
    func resetAll() {
        post(.init(kind: .reset, index: 0, value: 0, instance: RackEngine.noInstance))
    }

    /// Samples of delay through the whole rack (modules with look-ahead report theirs).
    var latencySamples: Int {
        (uiSnapshot?.nodes ?? []).reduce(0) { $0 + ($1?.processor.latencySamples ?? 0) }
    }

    /// Main thread: release snapshots the audio thread has finished with.
    func drainRetired() {
        var released: [Snapshot] = []
        handoverLock.withLock {
            for i in retired.indices {
                if let s = retired[i] { released.append(s); retired[i] = nil }
            }
        }
        released.removeAll()   // the last references go here, on the main thread
    }

    /// Main thread: what the meters, module lamps and synced faces show. Returns false when
    /// the audio thread has published nothing since the last call (no audio running).
    func fetchTelemetry(into frame: inout RackTelemetryFrame) -> Bool {
        telemetryLock.lock()
        defer { telemetryLock.unlock() }
        frame.transport = pubTransport
        guard pubFresh else { return false }
        frame.input = pubIn
        frame.output = pubOut
        frame.modules.removeAll(keepingCapacity: true)
        for i in 0..<RackEngine.slotCount where pubIDs[i] != RackEngine.noInstance {
            frame.modules.append((pubIDs[i], pubModules[i]))
            pubModules[i] = ModuleTelemetry()
        }
        pubIn.clearForNextPeriod()
        pubOut.clearForNextPeriod()
        pubFresh = false
        return true
    }

    private func makeNode(_ slot: RackSlotState) -> RackNode? {
        guard let d = slot.descriptor else { return nil }
        let processor = d.make()
        processor.prepare(sampleRate: sampleRate, maximumFrames: maximumFrames)
        for spec in d.parameters { processor.setParameter(spec.id, value: slot.value(spec)) }
        processor.reset()     // start on the values, not gliding up to them
        let node = SlotNode(instanceID: slot.id, processor: processor, correlated: d.dryWetIsCorrelated, maximumFrames: maximumFrames)
        node.configureSmoothing(sampleRate: sampleRate)
        node.dryWet.set(slot.dryWet)
        node.dryWet.snap()
        node.setBypassed(slot.bypassed)
        node.inCircuit.snap()
        return RackNode(node: node, typeID: slot.typeID, specs: d.parameters)
    }

    private func post(_ message: Message) {
        mailboxLock.withLock {
            if mailboxCount == RackEngine.mailboxCapacity {
                // Full (the audio is not running): drop the oldest change.
                mailboxHead = (mailboxHead + 1) % RackEngine.mailboxCapacity
                mailboxCount -= 1
            }
            mailbox[(mailboxHead + mailboxCount) % RackEngine.mailboxCapacity] = message
            mailboxCount += 1
        }
    }

    // MARK: - Audio thread

    /// Audio thread. Processes `frames` of stereo in place. Never allocates, never waits.
    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int, transport hostTransport: RackTransport) {
        // 1. Adopt a new snapshot, then the values meant for it. If the hand-over lock is
        //    busy, both wait one block, so a value never arrives before its module.
        if handoverLock.tryLock() {
            if let next = pending, let place = retired.firstIndex(where: { $0 == nil }) {
                retired[place] = audioSnapshot
                audioSnapshot = next
                pending = nil
            }
            handoverLock.unlock()
            drainMailbox()
        }
        let snapshot = audioSnapshot

        // 2. The clock.
        var transport = hostTransport
        if !transport.fromHost {
            transport.playing = ownClockPlaying
            transport.tempo = ownClockTempo
            transport.beat = Double(ownPositionFrames) / sampleRateForAudio * ownClockTempo / 60
            if ownClockPlaying { ownPositionFrames += Int64(frames) } else { ownPositionFrames = 0 }
        }
        hostClock.tempo = transport.tempo
        hostClock.playing = transport.playing
        hostClock.beat = transport.beat
        hostClock.beatsPerBar = transport.beatsPerBar
        lastTransport.playing = transport.playing
        lastTransport.tempo = transport.tempo
        lastTransport.beatsPerBar = Int(transport.beatsPerBar)
        lastTransport.sampleRate = sampleRateForAudio
        lastTransport.positionFrames = Int64(transport.beat * 60 / max(transport.tempo, 1) * sampleRateForAudio)

        // 3. Trim → modules → output, in chunks no bigger than the nodes were built for.
        let chunk = max(1, snapshot.maximumFrames)
        var offset = 0
        while offset < frames {
            let n = min(chunk, frames - offset)
            let l = left + offset, r = right + offset
            for i in 0..<n {
                let g = inputGain.step()
                l[i] *= g
                r[i] *= g
                accIn.accumulate(l[i], r[i])
            }
            accIn.finishBlock()
            let block = StereoBlock(left: l, right: r, frames: n)
            for case let node? in snapshot.nodes {
                node.node.process(block)
            }
            for i in 0..<n {
                let g = outputGain.step()
                var a = l[i] * g, b = r[i] * g
                if !a.isFinite { a = 0 }     // a module never hands the host a NaN
                if !b.isFinite { b = 0 }
                l[i] = a
                r[i] = b
                accOut.accumulate(a, b)
            }
            accOut.finishBlock()
            offset += n
        }

        // 4. Publish (skipped, never waited for, if the screen is reading right now).
        publish(snapshot)
    }

    private var sampleRateForAudio: Double { hostClock.sampleRate }

    /// Audio thread: a value the host scheduled in the render call (sample-accurate
    /// automation, applied at the block start). It goes straight to the module and is noted
    /// for the screen, which moves the knob when it next drains `drainHostValues`.
    func applyHostValueOnAudioThread(address: UInt64, value: Double) {
        guard let target = RackAddress(address) else { return }
        switch target {
        case .input: inputGain.set(Gain.linear(fromDecibels: inputSpec.clamped(value)))
        case .output: outputGain.set(Gain.linear(fromDecibels: outputSpec.clamped(value)))
        case .parameter(let slot, let index):
            guard slot < audioSnapshot.nodes.count, let node = audioSnapshot.nodes[slot], index < node.specs.count else { return }
            node.processor.setParameter(node.parameterIDs[index], value: node.specs[index].clamped(value))
        case .dryWet(let slot):
            guard slot < audioSnapshot.nodes.count, let node = audioSnapshot.nodes[slot] else { return }
            node.node.dryWet.set(min(max(value, 0), 1))
        case .bypass(let slot):
            guard slot < audioSnapshot.nodes.count, let node = audioSnapshot.nodes[slot] else { return }
            node.node.setBypassed(value >= 0.5)
        }
        guard hostValuesLock.tryLock() else { return }
        if hostValuesCount == RackEngine.hostValuesCapacity {
            hostValuesHead = (hostValuesHead + 1) % RackEngine.hostValuesCapacity
            hostValuesCount -= 1
        }
        hostValues[(hostValuesHead + hostValuesCount) % RackEngine.hostValuesCapacity] = (address, value)
        hostValuesCount += 1
        hostValuesLock.unlock()
    }

    /// Main thread: the host automation values the audio thread applied since last time.
    func drainHostValues(_ body: (UInt64, Double) -> Void) {
        var taken: [(UInt64, Double)] = []
        hostValuesLock.withLock {
            while hostValuesCount > 0 {
                taken.append(hostValues[hostValuesHead])
                hostValuesHead = (hostValuesHead + 1) % RackEngine.hostValuesCapacity
                hostValuesCount -= 1
            }
        }
        for (address, value) in taken { body(address, value) }
    }

    private func drainMailbox() {
        guard mailboxLock.tryLock() else { return }
        while mailboxCount > 0 {
            let m = mailbox[mailboxHead]
            mailboxHead = (mailboxHead + 1) % RackEngine.mailboxCapacity
            mailboxCount -= 1
            switch m.kind {
            case .inputGain: inputGain.set(m.value)
            case .outputGain: outputGain.set(m.value)
            case .reset:
                for case let node? in audioSnapshot.nodes { node.processor.reset() }
                ownPositionFrames = 0
            case .parameter:
                if let node = audioSnapshot.node(m.instance), node.parameterIDs.indices.contains(Int(m.index)) {
                    node.processor.setParameter(node.parameterIDs[Int(m.index)], value: m.value)
                }
            case .dryWet:
                if let node = audioSnapshot.node(m.instance) { node.node.dryWet.set(min(max(m.value, 0), 1)) }
            case .bypass:
                if let node = audioSnapshot.node(m.instance) { node.node.setBypassed(m.value >= 0.5) }
            }
        }
        mailboxLock.unlock()
    }

    private func publish(_ snapshot: Snapshot) {
        guard telemetryLock.tryLock() else { return }
        RackEngine.merge(accIn, into: &pubIn)
        RackEngine.merge(accOut, into: &pubOut)
        for i in 0..<RackEngine.slotCount {
            guard i < snapshot.nodes.count, let node = snapshot.nodes[i] else { pubIDs[i] = RackEngine.noInstance; continue }
            var t = ModuleTelemetry()
            node.processor.publishTelemetry(into: &t)
            t.effectiveWet = node.node.telemetry.effectiveWet
            if pubIDs[i] == node.instanceID {
                RackEngine.merge(t, into: &pubModules[i])
            } else {
                pubModules[i] = t
                pubIDs[i] = node.instanceID
            }
        }
        pubTransport = lastTransport
        pubFresh = true
        telemetryLock.unlock()
        accIn.clearForNextPeriod()
        accOut.clearForNextPeriod()
    }

    /// Peaks are maxima, energy adds up, a clip stays a clip until the screen has seen it.
    private static func merge(_ a: ChannelTelemetry, into p: inout ChannelTelemetry) {
        p.peakLeft = max(p.peakLeft, a.peakLeft)
        p.peakRight = max(p.peakRight, a.peakRight)
        p.prePeakLeft = max(p.prePeakLeft, a.peakLeft)
        p.prePeakRight = max(p.prePeakRight, a.peakRight)
        p.sumSquares += a.sumSquares
        p.sumSquaresLeft += a.sumSquaresLeft
        p.sumSquaresRight += a.sumSquaresRight
        p.sampleCount += a.sampleCount
        p.clipped = p.clipped || a.clipped
        p.active = p.active || a.active
    }

    private static func merge(_ a: ModuleTelemetry, into p: inout ModuleTelemetry) {
        p.peakLeft = max(p.peakLeft, a.peakLeft)
        p.peakRight = max(p.peakRight, a.peakRight)
        p.sumSquares += a.sumSquares
        p.sampleCount += a.sampleCount
        p.gainReductionDecibels = max(p.gainReductionDecibels, a.gainReductionDecibels)
        p.effectiveWet = a.effectiveWet
        p.detectedHz = a.detectedHz
        p.referenceHz = a.referenceHz
        p.readout = a.readout
    }
}

// MARK: - Parameter addresses (the AUv3's parameter tree and render-time automation)
//
//   1                      input trim, dB
//   2                      output level, dB
//   10000 + bay·1000 + i   parameter i of the module in that bay (descriptor order)
//   10000 + bay·1000 + 900 that bay's Dry/Wet (0…1)
//   10000 + bay·1000 + 901 that bay's bypass

enum RackAddress: Equatable {
    case input, output
    case parameter(slot: Int, index: Int)
    case dryWet(slot: Int)
    case bypass(slot: Int)

    static let slotBase: UInt64 = 10_000
    static let slotStride: UInt64 = 1_000

    init?(_ address: UInt64) {
        if address == 1 { self = .input; return }
        if address == 2 { self = .output; return }
        guard address >= RackAddress.slotBase else { return nil }
        let slot = Int((address - RackAddress.slotBase) / RackAddress.slotStride)
        let rest = Int((address - RackAddress.slotBase) % RackAddress.slotStride)
        guard slot < RackState.slotCount else { return nil }
        switch rest {
        case 900: self = .dryWet(slot: slot)
        case 901: self = .bypass(slot: slot)
        case 0..<900: self = .parameter(slot: slot, index: rest)
        default: return nil
        }
    }

    var address: UInt64 {
        switch self {
        case .input: return 1
        case .output: return 2
        case .parameter(let slot, let index): return RackAddress.slotBase + UInt64(slot) * RackAddress.slotStride + UInt64(index)
        case .dryWet(let slot): return RackAddress.slotBase + UInt64(slot) * RackAddress.slotStride + 900
        case .bypass(let slot): return RackAddress.slotBase + UInt64(slot) * RackAddress.slotStride + 901
        }
    }
}
