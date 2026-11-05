// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import SwiftUI
import UniformTypeIdentifiers

// MARK: - DAWBREAKER 500 RACK, the standalone app
//
// Import a song or a stem, play it through the rack, watch it on the input and output meters
// and on every module's own face. The AUv3 in the same app puts this rack in any host.

@main
struct Rack500App: App {
    @StateObject private var player = RackPlayer()

    var body: some Scene {
        WindowGroup {
            StandaloneRoot(player: player)
                .preferredColorScheme(.dark)
        }
    }
}

struct StandaloneRoot: View {
    @ObservedObject var player: RackPlayer

    var body: some View {
        if let unit = player.unit {
            StandaloneRack(player: player, unit: unit)
        } else {
            VStack(spacing: 14) {
                Text("500 RACK").font(.system(size: 28, weight: .black, design: .rounded)).kerning(2).foregroundStyle(Hardware.amber)
                if let error = player.loadError {
                    Text(error).font(.system(size: 13)).foregroundStyle(Hardware.ledRed).multilineTextAlignment(.center).padding()
                } else {
                    ProgressView().tint(Hardware.amber)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Hardware.Art.surround.ignoresSafeArea())
        }
    }
}

struct StandaloneRack: View {
    @ObservedObject var player: RackPlayer
    let unit: RackAudioUnit
    @State private var importing = false
    @State private var showingLibrary = false
    @State private var showingRacks = false
    @State private var savingRack = false
    @State private var rackName = ""

    var body: some View {
        RackScreen(session: unit.session, clock: unit.clock,
                   files: RackFileActions(save: { rackName = unit.session.rack.name; savingRack = true },
                                          open: { showingRacks = true })) {
            PlayerBar(player: player, onImport: { importing = true }, onLibrary: { showingLibrary = true })
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { player.importFile(url) }
        }
        .sheet(isPresented: $showingLibrary) {
            AudioLibrarySheet(player: player, onImport: { showingLibrary = false; importing = true })
                .paletteScene()
        }
        .sheet(isPresented: $showingRacks) {
            RackLibrarySheet(session: unit.session).paletteScene()
        }
        .alert("Save Rack", isPresented: $savingRack) {
            TextField("Name", text: $rackName)
            Button("Save") { RackLibrary.save(unit.session, name: rackName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved racks are in the app's Racks folder (Files › On My iPad › 500 RACK).")
        }
        .alert("500 RACK", isPresented: Binding(get: { player.loadError != nil && player.unit != nil }, set: { if !$0 { player.clearError() } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(player.loadError ?? "")
        }
    }
}

// MARK: - Transport bar

struct PlayerBar: View {
    @PaletteWatch() private var paletteWatch: ColorPalette
    @ObservedObject var player: RackPlayer
    let onImport: () -> Void
    let onLibrary: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HardwareKey(title: "IMPORT", icon: "square.and.arrow.down.on.square", action: onImport)
            HardwareKey(title: "SONGS", icon: "music.note.list", action: onLibrary)
            HStack(spacing: 6) {
                ConsoleKeyCap(icon: "backward.end.fill", lit: false, tint: Hardware.amber, width: 40, height: 32, iconSize: 14)
                    .onTapGesture { player.seek(toFraction: 0) }
                    .accessibilityLabel("Go to start")
                ConsoleKeyCap(icon: player.isPlaying ? "pause.fill" : "play.fill", lit: player.isPlaying, tint: Hardware.ledGreen, width: 52, height: 32, iconSize: 15)
                    .onTapGesture { player.togglePlay() }
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                ConsoleKeyCap(icon: "stop.fill", lit: false, tint: Hardware.amber, width: 40, height: 32, iconSize: 14)
                    .onTapGesture { player.stop() }
                    .accessibilityLabel("Stop")
                ConsoleKeyCap(icon: "repeat", lit: player.loop, tint: Hardware.capAmber, width: 40, height: 32, iconSize: 14)
                    .onTapGesture { player.loop.toggle() }
                    .accessibilityLabel("Loop")
                    .accessibilityValue(player.loop ? "On" : "Off")
            }
            .opacity(player.hasFile ? 1 : 0.45)
            .disabled(!player.hasFile)
            WaveformStrip(player: player)
                .frame(height: 40)
            Text("\(PlayerBar.time(player.positionSeconds)) / \(PlayerBar.time(player.durationSeconds))")
                .font(Hardware.readout(12)).foregroundStyle(Hardware.amber)
                .frame(width: 112)
            TempoField(player: player)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Hardware.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(paletteWatch.divider).frame(height: 1) }
    }

    static func time(_ s: Double) -> String {
        guard s.isFinite, s > 0 else { return "0:00.0" }
        let m = Int(s) / 60
        return String(format: "%d:%04.1f", m, s - Double(m * 60))
    }
}

/// The song's overview with the playhead. Tap or drag to move through it.
struct WaveformStrip: View {
    @ObservedObject var player: RackPlayer

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let progress = player.durationSeconds > 0 ? player.positionSeconds / player.durationSeconds : 0
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5).fill(Hardware.Art.glass)
                if player.overview.isEmpty {
                    Text(player.fileName ?? "IMPORT A SONG OR STEM TO PLAY IT THROUGH THE RACK")
                        .font(Hardware.label(10)).foregroundStyle(Hardware.textSecondary).lineLimit(1)
                        .padding(.horizontal, 10)
                } else {
                    Canvas { ctx, size in
                        let n = player.overview.count
                        let step = size.width / CGFloat(max(n, 1))
                        let played = CGFloat(progress) * size.width
                        for (i, v) in player.overview.enumerated() {
                            let x = CGFloat(i) * step
                            let bar = max(1, CGFloat(v) * (size.height - 8))
                            let rect = CGRect(x: x, y: (size.height - bar) / 2, width: max(step - 0.5, 0.5), height: bar)
                            ctx.fill(Path(rect), with: .color(x < played ? Hardware.amber : Hardware.amber.opacity(0.35)))
                        }
                        ctx.fill(Path(CGRect(x: played - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
                    }
                    Text(player.fileName ?? "").font(Hardware.label(9)).foregroundStyle(Color.white.opacity(0.85))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
                        .padding(4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { g in
                player.seek(toFraction: Double(g.location.x / max(w, 1)))
            })
        }
        .accessibilityElement()
        .accessibilityLabel(player.fileName ?? "No song loaded")
        .accessibilityValue(PlayerBar.time(player.positionSeconds))
        .accessibilityAdjustableAction { direction in
            let delta = direction == .increment ? 0.05 : -0.05
            let now = player.durationSeconds > 0 ? player.positionSeconds / player.durationSeconds : 0
            player.seek(toFraction: now + delta)
        }
    }
}

/// The tempo synced modules (ECHO, TAPE ECHO, MOTION, PULSE FX) follow in the standalone app.
struct TempoField: View {
    @ObservedObject var player: RackPlayer

    var body: some View {
        HStack(spacing: 4) {
            Button { player.tempo = max(40, (player.tempo - 1).rounded()) } label: { Image(systemName: "minus") }
            Text(String(format: "%.0f", player.tempo)).font(Hardware.readout(13)).foregroundStyle(Hardware.amber).frame(width: 34)
            Button { player.tempo = min(240, (player.tempo + 1).rounded()) } label: { Image(systemName: "plus") }
            EngravedLabel(text: "BPM", size: 8, color: Hardware.textSecondary)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Hardware.textPrimary)
        .padding(.horizontal, 8).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 4).fill(Hardware.Art.glass))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tempo")
        .accessibilityValue(String(format: "%.0f BPM", player.tempo))
        .accessibilityAdjustableAction { d in player.tempo = min(240, max(40, player.tempo + (d == .increment ? 1 : -1))) }
    }
}

// MARK: - Songs

struct AudioLibrarySheet: View {
    @ObservedObject var player: RackPlayer
    let onImport: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if player.library.isEmpty {
                    Text("No songs yet. Import a file, or drop audio into Files › On My iPad › 500 RACK › Audio.")
                        .font(.system(size: 13)).foregroundStyle(Hardware.textSecondary)
                }
                ForEach(player.library, id: \.self) { url in
                    Button {
                        player.open(url)
                        dismiss()
                    } label: {
                        HStack {
                            Image(systemName: "waveform").foregroundStyle(Hardware.amber)
                            Text(url.deletingPathExtension().lastPathComponent).foregroundStyle(Hardware.textPrimary)
                            Spacer()
                            Text(url.pathExtension.uppercased()).font(Hardware.label(9)).foregroundStyle(Hardware.textSecondary)
                        }
                    }
                    .listRowBackground(Hardware.panel)
                }
                .onDelete { offsets in
                    for i in offsets { player.delete(player.library[i]) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Hardware.popover)
            .navigationTitle("Songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button("Import…", action: onImport) }
            }
            .onAppear { player.refreshLibrary() }
        }
    }
}
