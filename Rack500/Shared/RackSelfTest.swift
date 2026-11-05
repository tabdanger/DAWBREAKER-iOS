// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import Foundation

// MARK: - Launch self-test (debug builds of the standalone app)
//
// Like DAWBREAKER's Tests/SelfTest.swift: checks the rack's rules every debug launch and
// prints what failed. No audio device is needed; the engine is driven directly.

enum RackSelfTest {
    static func failures() -> [String] {
        var f: [String] = []

        // Addresses round-trip, and nothing else decodes.
        let addresses: [RackAddress] = [.input, .output, .parameter(slot: 0, index: 0), .parameter(slot: 7, index: 12), .dryWet(slot: 3), .bypass(slot: 7)]
        for a in addresses where RackAddress(a.address) != a { f.append("Address \(a) does not round-trip") }
        if RackAddress(0) != nil || RackAddress(10_000 + 8 * 1_000) != nil { f.append("Out-of-range addresses must not decode") }

        // A rack value survives a file round trip and is normalized (8 bays, known modules, clamped values).
        var rack = RackState()
        rack.slots[0] = RackSlotState(typeID: "danger.trim")
        rack.slots[0]?.parameters["trim.input"] = 99
        rack.slots[2] = RackSlotState(typeID: "danger.unknown")
        rack.slots += [nil]
        rack.normalize()
        if rack.slots.count != RackState.slotCount { f.append("A rack must have exactly \(RackState.slotCount) bays") }
        if rack.slots[2] != nil { f.append("Unknown modules must be dropped") }
        if rack.slots[0]?.parameters["trim.input"] != 24 { f.append("Values must be clamped to the parameter's range") }
        if let data = try? rack.encoded(), let back = try? RackState.decoded(from: data) {
            if back != rack { f.append("A rack must survive a save / open round trip") }
        } else {
            f.append("A rack must encode and decode")
        }

        // Every factory chain loads (Red Clip steps left out), into at most eight bays.
        for chain in FactoryChains.all {
            let r = RackState(chain: chain)
            if r.slots.compactMap({ $0 }).isEmpty { f.append("Factory chain \(chain.id) loads no modules") }
        }

        // Every module renders finite audio through the engine, and an edit reaches it.
        let engine = RackEngine()
        engine.configure(sampleRate: 48000, maximumFrames: 512)
        let frames = 512
        let left = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        defer { left.deallocate(); right.deallocate() }
        var phase = 0.0
        for chunk in stride(from: 0, to: EffectCatalog.all.count, by: RackState.slotCount) {
            var state = RackState()
            for (i, d) in EffectCatalog.all[chunk..<min(chunk + RackState.slotCount, EffectCatalog.all.count)].enumerated() {
                state.slots[i] = RackSlotState(typeID: d.typeID)
            }
            engine.sync(to: state)
            for _ in 0..<20 {
                for i in 0..<frames {
                    let s = Float(sin(phase)) * 0.5
                    phase += 2 * Double.pi * 220 / 48000
                    left[i] = s
                    right[i] = s
                }
                engine.render(left: left, right: right, frames: frames, transport: RackTransport())
                for i in 0..<frames where !left[i].isFinite || !right[i].isFinite {
                    f.append("Modules \(state.slots.compactMap { $0?.typeID }) produced a non-finite sample")
                    break
                }
            }
        }

        // Input trim: −24 dB on the rack reaches the output meter.
        var quiet = RackState()
        quiet.inputDecibels = -24
        engine.sync(to: quiet)
        var frame = RackTelemetryFrame()
        _ = engine.fetchTelemetry(into: &frame)
        for _ in 0..<40 {
            for i in 0..<frames { left[i] = 0.5; right[i] = 0.5 }
            engine.render(left: left, right: right, frames: frames, transport: RackTransport())
        }
        if engine.fetchTelemetry(into: &frame) {
            let peak = Double(max(frame.output.peakLeft, frame.output.peakRight))
            if abs(Gain.decibels(fromLinear: peak) - (Gain.decibels(fromLinear: 0.5) - 24)) > 0.5 {
                f.append("Input trim must reach the output meter (read \(Gain.decibels(fromLinear: peak)) dBFS)")
            }
        } else {
            f.append("Rendering must publish meter telemetry")
        }
        engine.drainRetired()
        return f
    }

    static func run() {
        #if DEBUG
        let f = failures()
        if f.isEmpty { print("500 RACK self-test: all passed") }
        for line in f { print("500 RACK self-test FAILED: \(line)") }
        #endif
    }
}
