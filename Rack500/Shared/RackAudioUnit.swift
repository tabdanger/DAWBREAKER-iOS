// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import AudioToolbox
import AVFoundation
import Foundation
import os

// MARK: - DAWBREAKER 500 RACK as an Audio Unit (AUv3 effect)
//
// One class for both products: the AUv3 extension creates it for a host (Logic Pro for iPad,
// GarageBand, AUM, Cubasis…), and the standalone app hosts the very same class in-process
// behind its file player. Inside it is the rack engine (`RackEngine`) and the rack's edit
// funnel (`Session`), which the rack screen and the 500-series faces drive.
//
// What the host sees:
// - Stereo in / stereo out (mono / mono works too: the rack runs stereo and folds back).
// - A parameter tree: input trim, output level, and for each loaded bay every module knob,
//   its Dry/Wet and its bypass (addresses in `RackAddress`). The tree is rebuilt when modules
//   are added, removed or moved, and the host is told (KVO on `parameterTree`).
// - Factory presets: DAWBREAKER's factory chains. User presets: the host's own, from
//   `fullState`, which carries the whole rack as JSON.
// - Latency: the sum of the loaded modules' look-ahead. Tail: 8 s for reverbs and echoes.

public final class RackAudioUnit: AUAudioUnit {
    /// The component the AUv3 extension registers (Info.plist AudioComponents).
    public static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: RackAudioUnit.fourCC("d5rk"),
        componentManufacturer: RackAudioUnit.fourCC("Dngr"),
        componentFlags: 0, componentFlagsMask: 0)
    /// The standalone app registers the class in-process under its own subtype, so it never
    /// picks up the installed extension instead.
    public static let inProcessDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: RackAudioUnit.fourCC("d5ra"),
        componentManufacturer: RackAudioUnit.fourCC("Dngr"),
        componentFlags: 0, componentFlagsMask: 0)
    public static let componentName = "Danger Audio: 500 RACK"
    static let stateKey = "dawbreaker500.rack"

    let engine = RackEngine()
    private(set) var session: Session!
    /// The screen's clock, made the first time the rack is shown (main thread).
    private(set) lazy var clock: DisplayClock = {
        let c = DisplayClock(engine: engine)
        c.onTick = { [weak self] in self?.pullHostAutomation() }
        return c
    }()

    private let kernel: RackRenderKernel
    private let shared = RackSharedState()
    private var inputBus: AUAudioUnitBus!
    private var outputBus: AUAudioUnitBus!
    private var inputBusArray: AUAudioUnitBusArray!
    private var outputBusArray: AUAudioUnitBusArray!
    private var tree: AUParameterTree?
    private var settingFromRack = false
    private var bypassed = false
    private var current: AUAudioUnitPreset?

    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        kernel = RackRenderKernel(engine: engine)
        try super.init(componentDescription: componentDescription, options: options)

        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        inputBus = try AUAudioUnitBus(format: format)
        outputBus = try AUAudioUnitBus(format: format)
        inputBus.maximumChannelCount = 2
        outputBus.maximumChannelCount = 2
        inputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
        outputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
        maximumFramesToRender = 1024

        let session = Session(engine: engine)
        self.session = session
        session.bridge = self
        session.onChange { [weak self] rack in
            guard let self else { return }
            self.shared.update(rack: rack, latency: self.shared.latency)
        }
        shared.update(rack: session.rack, latency: 0)
        rebuildParameterTree(session.rack)
    }

    // MARK: Busses and formats

    public override var inputBusses: AUAudioUnitBusArray { inputBusArray }
    public override var outputBusses: AUAudioUnitBusArray { outputBusArray }
    /// Mono → mono and stereo → stereo.
    public override var channelCapabilities: [NSNumber]? { [1, 1, 2, 2] }
    public override var canProcessInPlace: Bool { true }
    public override var tailTime: TimeInterval { 8 }
    public override var latency: TimeInterval { shared.latency }
    public override var supportsUserPresets: Bool { true }

    public override var shouldBypassEffect: Bool {
        get { bypassed }
        set { bypassed = newValue; kernel.bypassed = newValue }
    }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let inChannels = inputBus.format.channelCount, outChannels = outputBus.format.channelCount
        guard inChannels == outChannels, (1...2).contains(Int(outChannels)) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        let frames = Int(maximumFramesToRender)
        kernel.allocate(maximumFrames: frames, channels: Int(outChannels))
        kernel.musicalContext = musicalContextBlock
        kernel.transportState = transportStateBlock
        // Hosts call this on the main thread, with rendering stopped. (Not hopping to the main
        // queue: AVAudioEngine.start in the standalone app waits on it there.)
        engine.configure(sampleRate: outputBus.format.sampleRate, maximumFrames: frames)
        updateLatency()
    }

    public override func deallocateRenderResources() {
        kernel.musicalContext = nil
        kernel.transportState = nil
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let kernel = self.kernel
        return { actionFlags, timestamp, frameCount, outputBusNumber, outputData, events, pullInputBlock in
            kernel.render(actionFlags: actionFlags, timestamp: timestamp, frameCount: frameCount,
                          outputData: outputData, events: events, pullInputBlock: pullInputBlock)
        }
    }

    // MARK: Saved state (songs, user presets)

    public override var fullState: [String: Any]? {
        get {
            var state = super.fullState ?? [:]
            if let data = try? shared.rack.encoded() { state[RackAudioUnit.stateKey] = data }
            return state
        }
        set {
            super.fullState = newValue
            guard let data = newValue?[RackAudioUnit.stateKey] as? Data, let rack = try? RackState.decoded(from: data) else { return }
            shared.update(rack: rack, latency: shared.latency)
            onMain { [weak self] in
                guard let self else { return }
                self.session.replaceFromHost(rack)
                self.rebuildParameterTree(self.session.rack)
                self.updateLatency()
            }
        }
    }

    // MARK: Presets: DAWBREAKER's factory chains

    public override var factoryPresets: [AUAudioUnitPreset]? {
        FactoryChains.all.enumerated().map { i, chain in
            let p = AUAudioUnitPreset()
            p.number = i
            p.name = "\(chain.folder.capitalized) · \(chain.name)"
            return p
        }
    }

    public override var currentPreset: AUAudioUnitPreset? {
        get { current }
        set {
            guard let preset = newValue else { current = nil; return }
            current = preset
            if preset.number >= 0 {
                guard FactoryChains.all.indices.contains(preset.number) else { return }
                let rack = RackState(chain: FactoryChains.all[preset.number])
                shared.update(rack: rack, latency: shared.latency)
                onMain { [weak self] in
                    guard let self else { return }
                    self.session.replaceFromHost(rack)
                    self.rebuildParameterTree(self.session.rack)
                    self.updateLatency()
                }
            } else if let state = try? presetState(for: preset) {
                fullStateForDocument = state
            }
        }
    }

    // MARK: Parameter tree

    public override var parameterTree: AUParameterTree? {
        get { tree }
        set { /* the rack builds its own tree */ }
    }

    private func rebuildParameterTree(_ rack: RackState) {
        var children: [AUParameterNode] = [
            AUParameterTree.createParameter(withIdentifier: "input", name: "Input Trim", address: RackAddress.input.address,
                                            min: AUValue(RackState.gainRange.lowerBound), max: AUValue(RackState.gainRange.upperBound),
                                            unit: .decibels, unitName: nil, flags: RackAudioUnit.continuousFlags, valueStrings: nil, dependentParameters: nil),
            AUParameterTree.createParameter(withIdentifier: "output", name: "Output Level", address: RackAddress.output.address,
                                            min: AUValue(RackState.gainRange.lowerBound), max: AUValue(RackState.gainRange.upperBound),
                                            unit: .decibels, unitName: nil, flags: RackAudioUnit.continuousFlags, valueStrings: nil, dependentParameters: nil)
        ]
        for (bay, slot) in rack.bays {
            guard let slot, let d = slot.descriptor else { continue }
            var params: [AUParameterNode] = []
            for (i, spec) in d.parameters.enumerated() {
                params.append(RackAudioUnit.parameter(spec, address: RackAddress.parameter(slot: bay, index: i).address,
                                                      identifier: "b\(bay + 1)_\(spec.id.rawValue.replacingOccurrences(of: ".", with: "_"))",
                                                      name: "\(bay + 1) \(d.displayName) \(spec.label.capitalized)"))
            }
            params.append(AUParameterTree.createParameter(withIdentifier: "b\(bay + 1)_drywet", name: "\(bay + 1) \(d.displayName) Dry/Wet",
                                                          address: RackAddress.dryWet(slot: bay).address, min: 0, max: 1, unit: .generic,
                                                          unitName: nil, flags: RackAudioUnit.continuousFlags, valueStrings: nil, dependentParameters: nil))
            params.append(AUParameterTree.createParameter(withIdentifier: "b\(bay + 1)_in", name: "\(bay + 1) \(d.displayName) Bypass",
                                                          address: RackAddress.bypass(slot: bay).address, min: 0, max: 1, unit: .boolean,
                                                          unitName: nil, flags: RackAudioUnit.switchFlags, valueStrings: nil, dependentParameters: nil))
            children.append(AUParameterTree.createGroup(withIdentifier: "bay\(bay + 1)", name: "\(bay + 1) · \(d.displayName)", children: params))
        }
        let newTree = AUParameterTree.createTree(withChildren: children)
        for p in newTree.allParameters {
            if let v = RackAudioUnit.value(of: p.address, in: rack) { p.value = AUValue(v) }
        }
        let shared = self.shared
        newTree.implementorValueObserver = { [weak self] parameter, value in
            self?.hostChanged(address: parameter.address, value: Double(value))
        }
        newTree.implementorValueProvider = { parameter in
            AUValue(shared.value(of: parameter.address) ?? Double(parameter.value))
        }
        newTree.implementorStringFromValueCallback = { parameter, valuePointer in
            let v = Double(valuePointer?.pointee ?? parameter.value)
            return shared.text(for: parameter.address, value: v)
        }
        willChangeValue(forKey: "parameterTree")
        tree = newTree
        didChangeValue(forKey: "parameterTree")
    }

    private static let continuousFlags: AudioUnitParameterOptions = [.flag_IsReadable, .flag_IsWritable, .flag_CanRamp]
    private static let switchFlags: AudioUnitParameterOptions = [.flag_IsReadable, .flag_IsWritable]

    private static func parameter(_ spec: ParameterSpec, address: AUParameterAddress, identifier: String, name: String) -> AUParameter {
        let unit: AudioUnitParameterUnit
        var flags = continuousFlags
        var strings: [String]? = nil
        switch spec.unit {
        case .decibels: unit = .decibels
        case .percent: unit = .percent
        case .hertz: unit = .hertz
        case .milliseconds: unit = .milliseconds
        case .pan: unit = .pan
        case .none: unit = .generic
        case .toggle: unit = .boolean; flags = switchFlags
        case .steps: unit = .indexed; flags = switchFlags; strings = spec.stepNames
        }
        if spec.taper == .logarithmic { flags.insert(.flag_DisplayLogarithmic) }
        return AUParameterTree.createParameter(withIdentifier: identifier, name: name, address: address,
                                               min: AUValue(spec.minimum), max: AUValue(spec.maximum),
                                               unit: unit, unitName: nil, flags: flags, valueStrings: strings, dependentParameters: nil)
    }

    /// The rack value an address stands for.
    static func value(of address: AUParameterAddress, in rack: RackState) -> Double? {
        guard let target = RackAddress(address) else { return nil }
        switch target {
        case .input: return rack.inputDecibels
        case .output: return rack.outputDecibels
        case .parameter(let bay, let i):
            guard let slot = rack.slots[bay], let d = slot.descriptor, d.parameters.indices.contains(i) else { return nil }
            return slot.value(d.parameters[i])
        case .dryWet(let bay): return rack.slots[bay]?.dryWet
        case .bypass(let bay): return rack.slots[bay].map { $0.bypassed ? 1 : 0 }
        }
    }

    /// The rack's own name for an address: (instance, parameter) for `Session`.
    static func target(of address: AUParameterAddress, in rack: RackState) -> (UUID, ParameterID)? {
        guard let target = RackAddress(address) else { return nil }
        switch target {
        case .input: return (Session.rackInstance, Session.inputID)
        case .output: return (Session.rackInstance, Session.outputID)
        case .parameter(let bay, let i):
            guard let slot = rack.slots[bay], let d = slot.descriptor, d.parameters.indices.contains(i) else { return nil }
            return (slot.id, d.parameters[i].id)
        case .dryWet(let bay):
            guard let slot = rack.slots[bay] else { return nil }
            return (slot.id, ParameterLive.dryWetID)
        case .bypass:
            return nil     // bypass is structural in the rack (handled in hostChanged)
        }
    }

    static func address(instance: UUID, parameter: ParameterID, in rack: RackState) -> AUParameterAddress? {
        if instance == Session.rackInstance {
            return parameter == Session.inputID ? RackAddress.input.address : parameter == Session.outputID ? RackAddress.output.address : nil
        }
        guard let bay = rack.index(of: instance), let slot = rack.slots[bay] else { return nil }
        if parameter == ParameterLive.dryWetID { return RackAddress.dryWet(slot: bay).address }
        guard let i = slot.descriptor?.parameters.firstIndex(where: { $0.id == parameter }) else { return nil }
        return RackAddress.parameter(slot: bay, index: i).address
    }

    // MARK: Values from the host

    /// The host (automation lane, its own control, a MIDI-learn) set a parameter.
    private func hostChanged(address: AUParameterAddress, value: Double) {
        if settingFromRack { return }        // our own UI's change, already in the rack
        shared.setValue(address: address, value: value)
        onMain { [weak self] in self?.applyToRack(address: address, value: value) }
    }

    private func applyToRack(address: AUParameterAddress, value: Double) {
        guard let session else { return }
        if case .bypass(let bay)? = RackAddress(address) {
            if let slot = session.rack.slots[bay], slot.bypassed != (value >= 0.5) { session.toggleBypass(at: bay) }
            return
        }
        guard let target = RackAudioUnit.target(of: address, in: session.rack) else { return }
        session.applyFromHost(instance: target.0, target.1, value: value)
    }

    /// Render-time automation the audio thread already applied: move the knobs to match.
    private func pullHostAutomation() {
        engine.drainHostValues { address, value in
            self.shared.setValue(address: address, value: value)
            self.applyToRack(address: address, value: value)
        }
    }

    private var latencySeconds: Double {
        Double(engine.latencySamples) / max(engine.sampleRate, 1)
    }

    private func updateLatency() {
        let seconds = latencySeconds
        guard seconds != shared.latency else { return }
        willChangeValue(forKey: "latency")
        shared.update(rack: shared.rack, latency: seconds)
        didChangeValue(forKey: "latency")
    }

    private func onMain(_ body: @escaping () -> Void) {
        if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
    }

    static func fourCC(_ s: String) -> FourCharCode {
        s.utf8.prefix(4).reduce(0) { ($0 << 8) | FourCharCode($1) }
    }
}

// MARK: - Session → host

extension RackAudioUnit: RackHostBridge {
    func rackStructureChanged(_ rack: RackState) {
        shared.update(rack: rack, latency: shared.latency)
        rebuildParameterTree(rack)
        updateLatency()
    }

    func rackValueChanged(instance: UUID, parameter: ParameterID, value: Double) {
        guard let address = RackAudioUnit.address(instance: instance, parameter: parameter, in: session.rack),
              let p = tree?.parameter(withAddress: address) else { return }
        shared.setValue(address: address, value: value)
        settingFromRack = true
        p.setValue(AUValue(value), originator: nil)     // the host hears it (automation write)
        settingFromRack = false
    }
}

// MARK: - What other threads may read

/// The host can ask for state, values and latency from any thread. These copies are kept
/// up to date on the main thread and read under a lock.
final class RackSharedState {
    private let lock = RealtimeLock()
    private var _rack = RackState()
    private var _latency: Double = 0
    private var values: [AUParameterAddress: Double] = [:]

    var rack: RackState { lock.withLock { _rack } }
    var latency: Double { lock.withLock { _latency } }

    func update(rack: RackState, latency: Double) {
        var table: [AUParameterAddress: Double] = [:]
        table[RackAddress.input.address] = rack.inputDecibels
        table[RackAddress.output.address] = rack.outputDecibels
        for (bay, slot) in rack.bays {
            guard let slot, let d = slot.descriptor else { continue }
            for (i, spec) in d.parameters.enumerated() { table[RackAddress.parameter(slot: bay, index: i).address] = slot.value(spec) }
            table[RackAddress.dryWet(slot: bay).address] = slot.dryWet
            table[RackAddress.bypass(slot: bay).address] = slot.bypassed ? 1 : 0
        }
        lock.withLock {
            _rack = rack
            _latency = latency
            values = table
        }
    }

    func setValue(address: AUParameterAddress, value: Double) {
        lock.withLock { values[address] = value }
    }

    func value(of address: AUParameterAddress) -> Double? {
        lock.withLock { values[address] }
    }

    /// The text a host shows for a value: the module's own formatting (DAWBREAKER's parameter map).
    func text(for address: AUParameterAddress, value: Double) -> String {
        guard let target = RackAddress(address) else { return String(format: "%.2f", value) }
        switch target {
        case .input: return Session.inputSpec.formatted(value)
        case .output: return Session.outputSpec.formatted(value)
        case .dryWet: return String(format: "%.0f %% wet", value * 100)
        case .bypass: return value >= 0.5 ? "Bypassed" : "In"
        case .parameter(let bay, let i):
            let r = rack
            guard let slot = r.slots[bay], let d = slot.descriptor, d.parameters.indices.contains(i) else { return String(format: "%.2f", value) }
            return d.parameters[i].formatted(value)
        }
    }
}

// MARK: - The render kernel (audio thread)

/// Owns the scratch buffers and does the host's render call. Captured by the render block
/// (never the audio unit itself). Buffers grow in `allocate` only, while rendering is off.
final class RackRenderKernel {
    let engine: RackEngine
    var musicalContext: AUHostMusicalContextBlock?
    var transportState: AUHostTransportStateBlock?
    var bypassed = false

    private var capacity = 0
    private var channels = 2
    private var left: UnsafeMutablePointer<Float>
    private var right: UnsafeMutablePointer<Float>
    private let inputList: UnsafeMutableAudioBufferListPointer

    init(engine: RackEngine) {
        self.engine = engine
        left = .allocate(capacity: 1)
        right = .allocate(capacity: 1)
        inputList = AudioBufferList.allocate(maximumBuffers: 2)
    }

    deinit {
        left.deallocate()
        right.deallocate()
        free(inputList.unsafeMutablePointer)
    }

    func allocate(maximumFrames: Int, channels: Int) {
        self.channels = channels
        guard maximumFrames > capacity else { return }
        left.deallocate()
        right.deallocate()
        left = .allocate(capacity: maximumFrames)
        right = .allocate(capacity: maximumFrames)
        left.initialize(repeating: 0, count: maximumFrames)
        right.initialize(repeating: 0, count: maximumFrames)
        capacity = maximumFrames
    }

    func render(actionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                timestamp: UnsafePointer<AudioTimeStamp>,
                frameCount: AUAudioFrameCount,
                outputData: UnsafeMutablePointer<AudioBufferList>,
                events: UnsafePointer<AURenderEvent>?,
                pullInputBlock: AURenderPullInputBlock?) -> AUAudioUnitStatus {
        let frames = Int(frameCount)
        guard frames <= capacity else { return kAudioUnitErr_TooManyFramesToProcess }
        guard let pullInputBlock else { return kAudioUnitErr_NoConnection }

        // 1. Pull the input into our own buffers.
        let bytes = UInt32(frames * MemoryLayout<Float>.size)
        inputList.count = channels
        for ch in 0..<channels {
            inputList[ch].mNumberChannels = 1
            inputList[ch].mDataByteSize = bytes
            inputList[ch].mData = UnsafeMutableRawPointer(ch == 0 ? left : right)
        }
        var pullFlags = AudioUnitRenderActionFlags()
        let status = pullInputBlock(&pullFlags, timestamp, frameCount, 0, inputList.unsafeMutablePointer)
        if status != noErr { return status }
        // The host may hand back its own buffers instead of filling ours.
        for ch in 0..<channels {
            let mine = ch == 0 ? left : right
            if let data = inputList[ch].mData, data != UnsafeMutableRawPointer(mine) {
                mine.update(from: data.assumingMemoryBound(to: Float.self), count: frames)
            }
        }
        if channels == 1 { right.update(from: left, count: frames) }

        // 2. Render-time automation, then the host's clock.
        var event = events
        while let e = event {
            let type = e.pointee.head.eventType
            if type == .parameter || type == .parameterRamp {
                let p = e.pointee.parameter
                engine.applyHostValueOnAudioThread(address: p.parameterAddress, value: Double(p.value))
            }
            event = UnsafePointer(e.pointee.head.next)
        }
        var transport = RackTransport()
        if let musicalContext {
            var tempo = 0.0, numerator = 0.0, beat = 0.0
            if musicalContext(&tempo, &numerator, nil, &beat, nil, nil) {
                transport.tempo = tempo > 0 ? tempo : 120
                transport.beatsPerBar = numerator > 0 ? numerator : 4
                transport.beat = beat
                transport.fromHost = true
            }
        }
        if let transportState {
            var flags = AUHostTransportStateFlags()
            if transportState(&flags, nil, nil, nil) {
                transport.playing = flags.contains(.moving)
                transport.fromHost = true
            }
        }

        // 3. The rack (unless the host bypassed us: then the input passes untouched).
        if !bypassed {
            engine.render(left: left, right: right, frames: frames, transport: transport)
        }

        // 4. Out.
        let out = UnsafeMutableAudioBufferListPointer(outputData)
        for ch in 0..<min(out.count, 2) {
            let source = ch == 0 ? left : right
            if channels == 1 && ch == 0 {
                // Mono out: fold the rack's stereo back down.
                for i in 0..<frames { left[i] = (left[i] + right[i]) * 0.5 }
            }
            if out[ch].mData == nil {
                out[ch].mData = UnsafeMutableRawPointer(source)
            } else if let data = out[ch].mData, data != UnsafeMutableRawPointer(source) {
                data.assumingMemoryBound(to: Float.self).update(from: source, count: frames)
            }
            out[ch].mDataByteSize = bytes
        }
        return noErr
    }
}
