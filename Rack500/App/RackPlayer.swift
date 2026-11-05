// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import AVFoundation
import Combine
import Foundation

// MARK: - The standalone app's player
//
// file → player → converter → 500 RACK (the AUv3 class, in-process) → output.
//
// The rack is the same `RackAudioUnit` the extension gives hosts, registered in this process
// under its own subtype, so what you hear here is what you get in a DAW. The converter (a
// mixer node) turns any file (mono, stereo, any sample rate) into stereo at the device rate,
// so the rack always runs at the hardware rate.
//
// Imported files are copied into the app's Documents/Audio folder (also visible in the Files
// app), so they stay playable after the picker's access ends.

final class RackPlayer: ObservableObject {
    @Published private(set) var unit: RackAudioUnit?
    @Published private(set) var loadError: String?
    @Published private(set) var fileName: String?
    @Published private(set) var durationSeconds: Double = 0
    @Published private(set) var positionSeconds: Double = 0
    @Published private(set) var isPlaying = false
    @Published var loop = true { didSet { UserDefaults.standard.set(loop, forKey: Keys.loop) } }
    @Published var tempo: Double = 120 { didSet { unit?.engine.ownClockTempo = tempo; UserDefaults.standard.set(tempo, forKey: Keys.tempo) } }
    @Published private(set) var overview: [Float] = []
    @Published private(set) var library: [URL] = []

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let converter = AVAudioMixerNode()
    private var rackNode: AVAudioUnit?
    private var file: AVAudioFile?
    private var segmentStart: AVAudioFramePosition = 0
    private var scheduleToken = 0
    private var ticker: Timer?
    private var saveWork: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    private enum Keys {
        static let rack = "DAWBREAKER500.LastRack.v1"
        static let file = "DAWBREAKER500.LastFile.v1"
        static let loop = "DAWBREAKER500.Loop.v1"
        static let tempo = "DAWBREAKER500.Tempo.v1"
    }

    static var audioFolder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    init() {
        RackSelfTest.run()      // debug builds only; before the rack's own engine claims the module clock
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Keys.loop) != nil { loop = defaults.bool(forKey: Keys.loop) }
        if defaults.object(forKey: Keys.tempo) != nil { tempo = min(max(defaults.double(forKey: Keys.tempo), 40), 240) }
        refreshLibrary()
        configureSession()
        loadRack()
    }

    deinit {
        ticker?.invalidate()
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    // MARK: Audio session and the rack

    private func configureSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [])
        try? s.setActive(true)
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            self.pause()
        })
        observers.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // A route change (headphones, interface) stopped the engine: rewire at the new rate.
            guard let self else { return }
            let wasPlaying = self.isPlaying
            self.pause()
            self.wireRack()
            try? self.engine.start()
            if wasPlaying { self.play() }
        })
    }

    private func loadRack() {
        AUAudioUnit.registerSubclass(RackAudioUnit.self, as: RackAudioUnit.inProcessDescription,
                                     name: RackAudioUnit.componentName, version: 0x0001_0000)
        AVAudioUnit.instantiate(with: RackAudioUnit.inProcessDescription, options: []) { [weak self] avUnit, error in
            DispatchQueue.main.async {
                guard let self else { return }
                guard let avUnit, let rack = avUnit.auAudioUnit as? RackAudioUnit else {
                    self.loadError = "The rack could not start: \(error?.localizedDescription ?? "unknown error")"
                    return
                }
                self.rackNode = avUnit
                self.engine.attach(self.player)
                self.engine.attach(self.converter)
                self.engine.attach(avUnit)
                rack.engine.ownClockTempo = self.tempo
                // Last session's rack, saved on every change.
                if let data = UserDefaults.standard.data(forKey: Keys.rack), let saved = try? RackState.decoded(from: data) {
                    rack.session.replaceFromHost(saved)
                    rack.rackStructureChanged(rack.session.rack)
                }
                rack.session.onChange { [weak self] state in self?.scheduleSave(state) }
                self.unit = rack
                self.wireRack()
                // Run the audio from the start, so the rack is live (meters, tails, every
                // knob reaching the modules) before the first Play.
                try? self.engine.start()
                if let last = UserDefaults.standard.string(forKey: Keys.file) {
                    let url = RackPlayer.audioFolder.appendingPathComponent(last)
                    if FileManager.default.fileExists(atPath: url.path) { self.open(url) }
                }
            }
        }
    }

    /// converter → rack → main mixer, stereo at the hardware rate.
    private func wireRack() {
        guard let rackNode else { return }
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard let stereo = AVAudioFormat(standardFormatWithSampleRate: rate > 0 ? rate : 48000, channels: 2) else { return }
        engine.disconnectNodeOutput(converter)
        engine.disconnectNodeOutput(rackNode)
        engine.connect(converter, to: rackNode, format: stereo)
        engine.connect(rackNode, to: engine.mainMixerNode, format: stereo)
        if let file {
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: converter, format: file.processingFormat)
        }
        engine.prepare()
    }

    private func scheduleSave(_ state: RackState) {
        saveWork?.cancel()
        let work = DispatchWorkItem {
            if let data = try? state.encoded() { UserDefaults.standard.set(data, forKey: Keys.rack) }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func clearError() { loadError = nil }

    // MARK: Files

    /// A file the user picked (Files, iCloud Drive, a USB drive…): copy it in, then open it.
    func importFile(_ picked: URL) {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        var target = RackPlayer.audioFolder.appendingPathComponent(picked.lastPathComponent)
        if picked.standardizedFileURL.deletingLastPathComponent() != RackPlayer.audioFolder.standardizedFileURL {
            // Keep both if a different file has the same name.
            var n = 2
            let base = target.deletingPathExtension().lastPathComponent, ext = target.pathExtension
            while FileManager.default.fileExists(atPath: target.path) {
                target = RackPlayer.audioFolder.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
                n += 1
            }
            do {
                try FileManager.default.copyItem(at: picked, to: target)
            } catch {
                loadError = "Couldn't import \(picked.lastPathComponent): \(error.localizedDescription)"
                return
            }
        } else {
            target = picked
        }
        refreshLibrary()
        open(target)
    }

    func open(_ url: URL) {
        do {
            let f = try AVAudioFile(forReading: url)
            stop()
            file = f
            fileName = url.deletingPathExtension().lastPathComponent
            durationSeconds = Double(f.length) / f.processingFormat.sampleRate
            positionSeconds = 0
            segmentStart = 0
            loadError = nil
            UserDefaults.standard.set(url.lastPathComponent, forKey: Keys.file)
            wireRack()
            unit?.engine.resetAll()      // no tails from the last song
            buildOverview(url)
        } catch {
            loadError = "Couldn't open \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func delete(_ url: URL) {
        if url.lastPathComponent == UserDefaults.standard.string(forKey: Keys.file) {
            stop()
            file = nil
            fileName = nil
            overview = []
            durationSeconds = 0
            UserDefaults.standard.removeObject(forKey: Keys.file)
        }
        try? FileManager.default.removeItem(at: url)
        refreshLibrary()
    }

    func refreshLibrary() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: RackPlayer.audioFolder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        library = urls.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
    }

    // MARK: Transport

    var hasFile: Bool { file != nil }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard let file, rackNode != nil else { return }
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            loadError = "Audio couldn't start: \(error.localizedDescription)"
            return
        }
        var start = AVAudioFramePosition(positionSeconds * file.processingFormat.sampleRate)
        if start >= file.length - 64 { start = 0 }
        schedule(from: start)
        player.play()
        isPlaying = true
        unit?.engine.ownClockPlaying = true
        startTicker()
    }

    func pause() {
        guard isPlaying else { return }
        positionSeconds = currentSeconds()
        scheduleToken += 1
        player.stop()
        isPlaying = false
        unit?.engine.ownClockPlaying = false
        ticker?.invalidate()
    }

    func stop() {
        scheduleToken += 1
        player.stop()
        isPlaying = false
        unit?.engine.ownClockPlaying = false
        ticker?.invalidate()
        positionSeconds = 0
        segmentStart = 0
    }

    func seek(toFraction fraction: Double) {
        guard durationSeconds > 0 else { return }
        let seconds = min(max(fraction, 0), 1) * durationSeconds
        if isPlaying, let file {
            schedule(from: AVAudioFramePosition(seconds * file.processingFormat.sampleRate))
            player.play()
        }
        positionSeconds = seconds
    }

    private func schedule(from frame: AVAudioFramePosition) {
        guard let file else { return }
        scheduleToken += 1
        let token = scheduleToken
        player.stop()
        let start = min(max(frame, 0), max(file.length - 1, 0))
        segmentStart = start
        let count = AVAudioFrameCount(max(file.length - start, 1))
        player.scheduleSegment(file, startingFrame: start, frameCount: count, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { self?.segmentEnded(token) }
        }
    }

    private func segmentEnded(_ token: Int) {
        guard token == scheduleToken, isPlaying else { return }   // a stop or a seek, not the end
        if loop {
            schedule(from: 0)
            player.play()
            positionSeconds = 0
        } else {
            stop()
        }
    }

    private func currentSeconds() -> Double {
        guard let file else { return 0 }
        let rate = file.processingFormat.sampleRate
        guard let nodeTime = player.lastRenderTime, let t = player.playerTime(forNodeTime: nodeTime) else {
            return Double(segmentStart) / rate
        }
        return min(Double(segmentStart + t.sampleTime) / rate, durationSeconds)
    }

    private func startTicker() {
        ticker?.invalidate()
        let t = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            guard let self, self.isPlaying else { return }
            let s = self.currentSeconds()
            if abs(s - self.positionSeconds) > 0.01 { self.positionSeconds = s }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    // MARK: Waveform overview

    /// Peak per column for the transport bar's overview, read in the background.
    private func buildOverview(_ url: URL) {
        overview = []
        let columns = 600
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let f = try? AVAudioFile(forReading: url), f.length > 0 else { return }
            let per = max(1, Int(f.length) / columns)
            let chunk = AVAudioFrameCount(min(per, 1 << 16))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: chunk) else { return }
            var peaks = [Float](repeating: 0, count: columns)
            var column = 0, inColumn = 0, peak: Float = 0
            while column < columns {
                do { try f.read(into: buffer, frameCount: chunk) } catch { break }
                let n = Int(buffer.frameLength)
                if n == 0 { break }
                let channels = Int(buffer.format.channelCount)
                for i in 0..<n {
                    var v: Float = 0
                    for c in 0..<channels { if let d = buffer.floatChannelData?[c] { v = max(v, abs(d[i])) } }
                    peak = max(peak, v)
                    inColumn += 1
                    if inColumn >= per {
                        if column < columns { peaks[column] = peak }
                        column += 1; inColumn = 0; peak = 0
                    }
                }
            }
            let top = max(peaks.max() ?? 1, 0.001)
            let normalized = peaks.map { min($0 / top, 1) }
            DispatchQueue.main.async { self?.overview = normalized }
        }
    }
}
