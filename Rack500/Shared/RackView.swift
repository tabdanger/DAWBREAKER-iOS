// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import SwiftUI

// MARK: - The rack screen (standalone app and AUv3 alike)
//
// A 500-series lunchbox: eight bays between two rails, the input meter and trim on the left,
// the output meter, VU and level on the right. Each loaded bay shows the module's own
// DAWBREAKER face (`ModuleFace500`: the approved 1:1 faceplates, or the hardware gear faces,
// with every light, needle, reel and scope driven by the real DSP), with the rack's IN key
// and Dry/Wet slider around it. An empty bay offers the module list.

struct RackScreen<Top: View>: View {
    @PaletteWatch() private var paletteWatch: ColorPalette
    @ObservedObject var session: Session
    let clock: DisplayClock
    /// The standalone app's file / transport bar; the AUv3 passes `EmptyView()`.
    let top: Top
    /// Save / open .rack500 files (standalone). Nil in the AUv3: the host saves the rack.
    var files: RackFileActions?

    @State private var picker: BayTarget?

    init(session: Session, clock: DisplayClock, files: RackFileActions? = nil, @ViewBuilder top: () -> Top) {
        self.session = session
        self.clock = clock
        self.files = files
        self.top = top()
    }

    var body: some View {
        VStack(spacing: 0) {
            top
            RackToolbar(session: session, history: session.history, files: files)
            GeometryReader { geo in
                let faceHeight = RackScreen.faceHeight(for: geo.size.height)
                HStack(spacing: 0) {
                    RackMeterColumn(kind: .input, meter: clock.inputMeter,
                                    live: session.live(instance: Session.rackInstance, parameter: Session.inputID),
                                    height: geo.size.height)
                    ScrollView(.horizontal, showsIndicators: true) {
                        HStack(alignment: .top, spacing: 6) {
                            ForEach(0..<RackState.slotCount, id: \.self) { index in
                                RackBay(index: index, faceHeight: faceHeight) { picker = BayTarget(index: index) }
                            }
                        }
                        .padding(.horizontal, 10)
                        .frame(maxHeight: .infinity)
                        .background(RackRails())
                    }
                    RackMeterColumn(kind: .output, meter: clock.outputMeter,
                                    live: session.live(instance: Session.rackInstance, parameter: Session.outputID),
                                    height: geo.size.height)
                }
            }
            .background(Hardware.Art.surround)
        }
        .background(Hardware.surround.ignoresSafeArea())
        .environmentObject(session)
        .environmentObject(clock)
        .paletteScene()
        .sheet(item: $picker) { target in
            ModulePicker(bay: target.index, current: session.rack.slots[target.index]?.typeID) { typeID in
                session.insert(typeID: typeID, at: target.index)
                picker = nil
            }
            .paletteScene()
        }
        .onAppear { clock.start() }
        .onDisappear { clock.stop() }
    }

    /// Faces are drawn at one height that fits the window (never stretched): the rails, the
    /// bay header and the Dry/Wet slider take the rest.
    static func faceHeight(for available: CGFloat) -> CGFloat {
        min(max(available - 118, 260), 640)
    }
}

/// Which bay the module list is filling.
struct BayTarget: Identifiable {
    let index: Int
    var id: Int { index }
}

/// The standalone app's rack files. The AUv3 has none (the host keeps its state).
struct RackFileActions {
    var save: () -> Void
    var open: () -> Void
}

// MARK: - Toolbar: name, factory chains, files, undo

struct RackToolbar: View {
    @PaletteWatch() private var paletteWatch: ColorPalette
    @ObservedObject var session: Session
    @ObservedObject var history: RackHistory
    var files: RackFileActions?

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("DAWBREAKER").font(.system(size: 9, weight: .heavy)).kerning(2).foregroundStyle(Hardware.textSecondary)
                Text("500 RACK").font(.system(size: 15, weight: .black, design: .rounded)).kerning(1.5).foregroundStyle(Hardware.amber)
            }
            LCDGlass {
                Text(session.rack.name.uppercased())
                    .font(Hardware.readout(12)).lineLimit(1).minimumScaleFactor(0.6)
                    .padding(.horizontal, 10).frame(minWidth: 160, maxWidth: 300, minHeight: 28, alignment: .leading)
            }
            Menu {
                ForEach(FactoryChains.folders, id: \.self) { folder in
                    Menu(folder) {
                        ForEach(FactoryChains.chains(in: folder)) { chain in
                            Button(chain.name) { session.load(chain: chain) }
                        }
                    }
                }
            } label: {
                HardwareKeyLabel(title: "CHAINS", icon: "square.stack.3d.up")
            }
            if let files {
                HardwareKey(title: "OPEN", icon: "folder", action: files.open)
                HardwareKey(title: "SAVE", icon: "square.and.arrow.down", action: files.save)
            }
            Spacer(minLength: 4)
            HardwareKey(title: "UNDO", icon: "arrow.uturn.backward") { session.undo() }
                .disabled(!history.canUndo).opacity(history.canUndo ? 1 : 0.4)
                .accessibilityHint(history.undoLabel)
            HardwareKey(title: "REDO", icon: "arrow.uturn.forward") { session.redo() }
                .disabled(!history.canRedo).opacity(history.canRedo ? 1 : 0.4)
                .accessibilityHint(history.redoLabel)
            HardwareKey(title: "CLEAR", icon: "trash") { session.clearRack() }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Hardware.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(paletteWatch.divider).frame(height: 1) }
    }
}

// MARK: - A bay

struct RackBay: View {
    @PaletteWatch() private var paletteWatch: ColorPalette
    @EnvironmentObject var session: Session
    let index: Int
    let faceHeight: CGFloat
    let onPick: () -> Void

    static let emptyWidth: CGFloat = 150

    var body: some View {
        if let slot = session.rack.slots[index], let d = slot.descriptor {
            loaded(slot, d)
        } else {
            empty
        }
    }

    private func loaded(_ slot: RackSlotState, _ d: ProcessorDescriptor) -> some View {
        let width = RackBay.faceWidth(typeID: d.typeID, height: faceHeight)
        return VStack(spacing: 6) {
            RackBayHeader(index: index, slot: slot, descriptor: d, onReplace: onPick)
            ModuleFace500(instanceID: slot.id, descriptor: d, approvedHeight: faceHeight)
                .frame(width: width, height: faceHeight)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .opacity(slot.bypassed ? 0.55 : 1)
                .id(slot.id)
            BayDryWet(live: session.live(instance: slot.id, parameter: ParameterLive.dryWetID), instance: slot.id)
                .frame(width: max(width - 16, 110))
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 6)
        .frame(minWidth: 170)
    }

    private var empty: some View {
        Button(action: onPick) {
            VStack(spacing: 10) {
                Text("\(index + 1)").font(Hardware.label(11)).foregroundStyle(Hardware.capBlue)
                Image(systemName: "plus.circle").font(.system(size: 30, weight: .light)).foregroundStyle(Hardware.textSecondary)
                EngravedLabel(text: "ADD MODULE", size: 9, color: Hardware.textSecondary)
            }
            .frame(width: RackBay.emptyWidth, height: faceHeight + 46)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Hardware.textSecondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.25)))
            )
        }
        .buttonStyle(.plain)
        .padding(.vertical, 22)
        .padding(.horizontal, 6)
        .accessibilityLabel("Bay \(index + 1), empty. Add module")
    }

    /// Approved faces keep their printed proportions; the gear faces get DAWBREAKER's rack width.
    static func faceWidth(typeID: String, height: CGFloat) -> CGFloat {
        if let l = ApprovedFaces.layout(for: typeID) { return l.size.width * height / l.size.height }
        return min(470, max(340, height * 1.1))
    }
}

struct RackBayHeader: View {
    @PaletteWatch() private var paletteWatch: ColorPalette
    @EnvironmentObject var session: Session
    let index: Int
    let slot: RackSlotState
    let descriptor: ProcessorDescriptor
    let onReplace: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Text("\(index + 1)").font(Hardware.label(9)).foregroundStyle(Hardware.capBlue)
            Text(descriptor.displayName)
                .font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Hardware.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.5)
            Spacer(minLength: 2)
            SquareSwitch(title: "IN", isOn: !slot.bypassed, onColor: Hardware.capGreen, width: 28, height: 18) {
                session.toggleBypass(at: index)
            }
            Menu {
                Button { onReplace() } label: { Label("Replace…", systemImage: "arrow.left.arrow.right") }
                Button { session.resetModule(at: index) } label: { Label("Reset to Defaults", systemImage: "arrow.counterclockwise") }
                Divider()
                Button { session.move(from: index, to: index - 1) } label: { Label("Move Left", systemImage: "arrow.left") }
                    .disabled(index == 0)
                Button { session.move(from: index, to: index + 1) } label: { Label("Move Right", systemImage: "arrow.right") }
                    .disabled(index == RackState.slotCount - 1)
                Divider()
                Button(role: .destructive) { session.remove(at: index) } label: { Label("Remove", systemImage: "xmark") }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 16)).foregroundStyle(Hardware.textSecondary)
                    .frame(width: 26, height: 22).contentShape(Rectangle())
            }
            .accessibilityLabel("\(descriptor.displayName) options")
        }
        .padding(.horizontal, 2)
    }
}

/// Watches only its own Dry/Wet box, so dragging it redraws the slider and nothing else.
struct BayDryWet: View {
    @EnvironmentObject var session: Session
    @ObservedObject var live: ParameterLive
    let instance: UUID

    var body: some View {
        DryWetSlider(value: Binding(get: { live.value },
                                    set: { session.setParameter(instance: instance, ParameterLive.dryWetID, value: $0) }),
                     onBegin: { session.beginGesture() },
                     onEnd: { session.endGesture(label: "Dry/Wet") })
    }
}

/// The lunchbox: a dark frame with a screwed rail top and bottom.
struct RackRails: View {
    var body: some View {
        VStack(spacing: 0) {
            rail
            Hardware.Art.rail.opacity(0.6)
            rail
        }
    }

    private var rail: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.30), Color(white: 0.16)], startPoint: .top, endPoint: .bottom)
            GeometryReader { geo in
                let n = max(2, Int(geo.size.width / 64))
                ForEach(0..<n, id: \.self) { i in
                    Circle().fill(Color.black.opacity(0.75)).frame(width: 7, height: 7)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
                        .position(x: (CGFloat(i) + 0.5) * geo.size.width / CGFloat(n), y: geo.size.height / 2)
                }
            }
        }
        .frame(height: 16)
    }
}

// MARK: - Input / output meters

struct RackMeterColumn: View {
    enum Kind { case input, output }
    @PaletteWatch() private var paletteWatch: ColorPalette
    @EnvironmentObject var session: Session
    let kind: Kind
    let meter: ChannelMeter
    let live: ParameterLive
    let height: CGFloat

    var body: some View {
        let spec = kind == .input ? Session.inputSpec : Session.outputSpec
        VStack(spacing: 8) {
            EngravedLabel(text: kind == .input ? "IN" : "OUT", size: 11, color: Hardware.amber)
            HStack(alignment: .top, spacing: 4) {
                MeterScale()
                LEDMeterView(meter: meter, height: max(120, height - (kind == .output ? 230 : 160)), stereo: true)
            }
            PeakReadout(meter: meter)
            if kind == .output {
                VUMeterView(meter: meter, caption: "VU")
                    .frame(width: 84, height: 56)
                    .padding(.bottom, 12)
            }
            ParameterKnob(live: live, spec: spec, cap: kind == .input ? Hardware.capBlue : Hardware.capRed, size: 44,
                          set: { session.setParameter(instance: Session.rackInstance, spec.id, value: $0) },
                          begin: { session.beginGesture() },
                          end: { session.endGesture(label: spec.label) })
        }
        .padding(.vertical, 10)
        .frame(width: 96)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Hardware.panel)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(kind == .input ? "Input" : "Output")
    }
}

/// dB marks beside the ladder (0 at the top, -60 at the floor), on the ladder's own scale.
struct MeterScale: View {
    private let marks: [(String, Double)] = [("0", 0), ("-6", -6), ("-12", -12), ("-24", -24), ("-36", -36), ("-60", -60)]
    var body: some View {
        GeometryReader { geo in
            ForEach(marks, id: \.0) { mark in
                Text(mark.0).font(.system(size: 7, weight: .semibold, design: .monospaced)).foregroundStyle(Hardware.textSecondary)
                    .position(x: geo.size.width / 2, y: y(mark.1, height: geo.size.height))
            }
        }
        .frame(width: 18)
    }

    /// Where a level sits on the 24-segment ladder (LEDMeterView.threshold).
    private func y(_ dB: Double, height: CGFloat) -> CGFloat {
        let segments = 24
        var lit = 0
        for i in 0..<segments where dB >= LEDMeterView.threshold(segment: i, of: segments) { lit = i + 1 }
        let t = CGFloat(lit) / CGFloat(segments)
        return min(max(height * (1 - t) + 4, 4), height - 4)
    }
}

/// The held peak in dBFS, red once anything clipped (tap to clear).
struct PeakReadout: View {
    @ObservedObject var meter: ChannelMeter
    var body: some View {
        let peak = max(meter.holdLeft, meter.holdRight)
        Text(peak <= -89 ? "-inf" : String(format: "%+.1f", peak))
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(meter.clipped ? Color.white : Hardware.amber)
            .frame(width: 56, height: 18)
            .background(RoundedRectangle(cornerRadius: 3).fill(meter.clipped ? Hardware.ledRed : Hardware.Art.glass))
            .onTapGesture { meter.resetClip() }
            .accessibilityLabel("Peak")
            .accessibilityValue(peak <= -89 ? "silent" : String(format: "%.1f dB", peak))
    }
}
