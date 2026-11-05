// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import Combine
import Foundation
import QuartzCore
import SwiftUI
import UIKit

// MARK: - The rack's display scheduler
//
// Named `DisplayClock` because the reused faces ask for `@EnvironmentObject var clock:
// DisplayClock` and read `meter(module:)`, `transport` and `reduceMotion` from it. Like
// DAWBREAKER's, it is one CADisplayLink: each tick copies the engine's telemetry out (one
// short lock) and applies DAWBREAKER's own meter ballistics (`ChannelMeter`, `ModuleMeter`,
// copied verbatim by Rack500/generate.py) with the real elapsed time. A meter view watches
// only its own meter object, so a tick redraws meters and nothing else.

final class DisplayClock: ObservableObject {
    @Published private(set) var transport = TransportTelemetry()

    /// The rack's input (after the trim) and output (after the output level).
    let inputMeter = ChannelMeter()
    let outputMeter = ChannelMeter()

    private let engine: RackEngine
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var moduleMeters: [UUID: ModuleMeter] = [:]
    private var frame = RackTelemetryFrame()
    private var housekeeping = 0
    private var observers: [NSObjectProtocol] = []

    /// Runs on every tick before the meters (the AUv3 moves knobs to the host's automation here).
    var onTick: (() -> Void)?

    var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    var isRunning: Bool { link != nil }

    init(engine: RackEngine) {
        self.engine = engine
    }

    deinit {
        link?.invalidate()
    }

    func meter(module instanceID: UUID) -> ModuleMeter {
        if let m = moduleMeters[instanceID] { return m }
        let m = ModuleMeter()
        moduleMeters[instanceID] = m
        return m
    }

    /// Start ticking (the rack is on screen).
    func start() {
        guard link == nil else { return }
        let l = CADisplayLink(target: WeakTarget(self), selector: #selector(WeakTarget.tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
        lastTick = 0
    }

    /// Stop ticking (the rack left the screen). The audio keeps running regardless.
    func stop() {
        link?.invalidate()
        link = nil
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastTick == 0 ? 1.0 / 60.0 : min(max(now - lastTick, 1.0 / 240.0), 0.25)
        lastTick = now
        onTick?()

        let fresh = engine.fetchTelemetry(into: &frame)
        inputMeter.apply(frame.input, dt: dt, fresh: fresh)
        outputMeter.apply(frame.output, dt: dt, fresh: fresh)
        var seen = Set<UUID>()
        if fresh {
            for (id, t) in frame.modules {
                meter(module: id).apply(t, dt: dt, fresh: true)
                seen.insert(id)
            }
        }
        // Modules that published nothing this tick fall like a real lamp.
        for (id, m) in moduleMeters where !seen.contains(id) {
            m.apply(ModuleTelemetry(), dt: dt, fresh: false)
        }

        let t = frame.transport
        if t.playing != transport.playing || t.positionFrames != transport.positionFrames || t.tempo != transport.tempo
            || t.sampleRate != transport.sampleRate {
            transport = t
        }

        housekeeping += 1
        if housekeeping >= 60 {
            housekeeping = 0
            engine.drainRetired()
            // Meters for modules that left the rack.
            let live = Set((engine.uiSnapshot?.nodes ?? []).compactMap { $0?.instanceID })
            for id in moduleMeters.keys where !live.contains(id) { moduleMeters[id] = nil }
        }
    }
}

/// CADisplayLink keeps its target alive; this keeps the clock out of that cycle.
private final class WeakTarget: NSObject {
    weak var clock: DisplayClock?
    init(_ clock: DisplayClock) { self.clock = clock }
    @objc func tick(_ link: CADisplayLink) {
        if let clock { clock.tick(link) } else { link.invalidate() }
    }
}
