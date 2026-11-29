import SwiftUI

/// The panel, laid out like the Circuit Tracks: a column of buttons each side, eight track
/// columns between, square rows for the track buttons and the four pad rows (index.html).
struct PanelView: View {
    @EnvironmentObject var looper: Looper
    /// A track column's width: the pads are this square.
    let col: CGFloat

    static let side: CGFloat = 104, gap: CGFloat = 10, pad: CGFloat = 16
    /// Room at the top for the window's buttons (the panel runs under the title bar).
    static let top: CGFloat = 26
    static let rows: CGFloat = 46 + 86 + 48            // the logo row, the knobs, the row of buttons

    var body: some View {
        VStack(spacing: Self.gap) {
                BrandRow()
                KnobRow(col: col)
                HStack(spacing: Self.gap) {
                    NoteButton().frame(width: Self.side)
                    AuxRow()
                    ShiftButton().frame(width: Self.side)
                }.frame(height: 48)
                HStack(alignment: .top, spacing: Self.gap) {
                    LeftColumn(sq: col).frame(width: Self.side)
                    VStack(spacing: Self.gap) {
                        TrackRow(sq: col)
                        PageArea(sq: col)
                    }
                    RightColumn(sq: col).frame(width: Self.side)
                }
            }
            .padding(.horizontal, Self.pad).padding(.bottom, Self.pad).padding(.top, Self.top)
    }

    static func width(col: CGFloat) -> CGFloat { 2 * pad + 2 * side + 9 * gap + 8 * col }
    static func height(col: CGFloat) -> CGFloat { top + pad + rows + 5 * col + 7 * gap }
    /// The biggest column that fits a size (the pads are square, so it's whichever runs out first).
    static func col(fitting size: CGSize) -> CGFloat {
        let byWidth = (size.width - 2 * pad - 2 * side - 9 * gap) / 8
        let byHeight = (size.height - top - pad - rows - 7 * gap) / 5
        return max(60, min(byWidth, byHeight))
    }
}

// ---- the top rows ----------------------------------------------------------------------------------

struct BrandRow: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        HStack {
            HStack(spacing: 10) {
                Text("ZERKIT").font(.system(size: 30, weight: .heavy))
                Text("LOOPER").font(.system(size: 30, weight: .ultraLight))
            }
            .foregroundStyle(Theme.c("#eef0f3"))
            .frame(maxWidth: .infinity, alignment: .leading)
            let swing = looper.shiftDown
            LCD(value: Int(swing ? looper.engine.swing : looper.engine.bpm), unit: swing ? "SWING" : "BPM").equatable()
            HStack(spacing: 12) {
                Text(looper.projectName ?? "Untitled").font(.system(size: 13)).foregroundStyle(Theme.c(Theme.muted))
                    + Text(looper.dirty ? " •" : "").font(.system(size: 13)).foregroundStyle(Theme.c(Theme.accent))
                CircuitBadge(on: looper.circuitConnected).equatable()
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: 46)
        .padding(.horizontal, 6)
    }
}

struct CircuitBadge: View, Equatable {
    let on: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 6).fill(Theme.c("#e8eaee"))
            .frame(width: 38, height: 38)
            .overlay(Canvas { ctx, size in
                let s = 30.0 / 100, ox = (size.width - 30) / 2, oy = (size.height - 15) / 2
                var p = Path()
                func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
                p.move(to: pt(50, 25))
                p.addCurve(to: pt(12, 25), control1: pt(40, 10), control2: pt(12, 8))
                p.addCurve(to: pt(50, 25), control1: pt(12, 42), control2: pt(40, 40))
                p.addCurve(to: pt(88, 25), control1: pt(60, 10), control2: pt(88, 8))
                p.addCurve(to: pt(50, 25), control1: pt(88, 42), control2: pt(60, 40))
                ctx.stroke(p, with: .color(Theme.c(Theme.body)), style: StrokeStyle(lineWidth: 9 * s, lineJoin: .round))
            })
            .shadow(color: on ? Color(hex: "#5fc47a").opacity(0.6) : .clear, radius: on ? 8 : 0)
    }
}

struct KnobRow: View {
    @EnvironmentObject var looper: Looper
    let col: CGFloat
    var body: some View {
        let l = looper
        HStack(spacing: PanelView.gap) {
            Knob(value: l.levels.master, size: 60, label: "Master", dflt: 0.8, set: l.setMasterVolume)
                .frame(width: PanelView.side)
            ForEach(0..<Looper.trackCount, id: \.self) { t in
                Knob(value: l.audio.vol[t], color: l.inst(t).color, dflt: 0.8, pan: l.audio.pan[t], shiftHeld: { l.shiftDown },
                     set: { l.setVolume(t, $0) }, setPan: { l.setPan(t, $0) })
                    .frame(width: col)
            }
            let alt = l.shiftDown
            Knob(value: alt ? l.levels.click : l.levels.filter, size: 60, label: "Filter", shiftLabel: "Click", dflt: 0.5,
                 shiftHeld: { alt }, set: { alt ? l.setClickLevel($0) : l.setFilter($0) })
                .frame(width: PanelView.side)
        }
        .frame(height: 86)
    }
}

struct AuxRow: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        let l = looper, e = l.engine, sel = e.selected
        HStack(spacing: PanelView.gap) {
            PanelButton(tap: "Octave ▼", shift: "Track ▼", disabled: l.shiftDown ? !l.canTranspose : (l.isDrums(sel) || l.octaves[sel] <= 0)) {
                l.shifted() ? l.transpose(-1) : l.octave(-1)
            }
            PanelButton(tap: "Octave ▲", shift: "Track ▲", disabled: l.shiftDown ? !l.canTranspose : (l.isDrums(sel) || l.octaves[sel] >= 7)) {
                l.shifted() ? l.transpose(1) : l.octave(1)
            }
            PanelButton(tap: "Q") { l.quant() }
            TempoButton()
            PanelButton(tap: "Clear track", shift: "Trim",
                        on: l.shiftDown ? e.trimLength(sel) > 0 : !(e.tracks[sel].notes.isEmpty && e.tracks[sel].clips.isEmpty)) {
                l.shifted() ? l.trimTrack() : l.clearTrack()
            }
            PanelButton(tap: "Undo", shift: "Redo", on: !e.isEmpty() || e.canRedo()) { l.shifted() ? l.redo() : l.undo() }
            PanelButton(tap: "Save", shift: "Template", on: l.dirty) { l.shifted() ? l.saveTemplate() : l.save() }
            PanelButton(tap: "Open", shift: "New") { l.shifted() ? l.newProject() : l.openProject() }
        }
    }
}

/// Click: tap toggles the metronome; scroll over it (or hold it on the Circuit and turn the filter
/// knob) for the tempo, with Shift the swing.
struct TempoButton: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        let l = looper, e = l.engine
        let flash = NSColor(Theme.c(Theme.accent).opacity(0.25))
        PanelButton(tap: "Click", shift: "Swing", hold: "Tempo", tint: e.click ? Theme.accent : nil) { l.toggleClick() }
            .overlay(LiveLight(shape: .fill(radius: 7)) {
                let b = e.beat()
                return e.click && e.playing && b >= 0 && b.truncatingRemainder(dividingBy: 1) < 0.15 ? flash : nil
            }.allowsHitTesting(false))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.c("#4aa8c4"), lineWidth: l.holding == "tempo" ? 2 : 0).allowsHitTesting(false))
            .onScrollWheel { dy, shift in (shift || l.shiftDown) ? l.swing(dy) : l.tempo(dy) }
    }
}

struct NoteButton: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        let l = looper
        PanelButton(tap: l.notePanel ? "Hide" : "Play", pageOn: l.notePanel, action: { l.notePanel.toggle() }) {
            TypeIcon(kind: l.isDrums(l.engine.selected) ? .pads : .keys, color: Theme.c(Theme.text)).equatable().frame(width: 28, height: 14).padding(.top, 2)
        }
    }
}

struct ShiftButton: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        PanelButton(tap: "⇧ Shift", pageOn: looper.shiftDown) { looper.shiftLatch.toggle() }
    }
}

// ---- the side columns -----------------------------------------------------------------------------

struct LeftColumn: View {
    @EnvironmentObject var looper: Looper
    let sq: CGFloat
    var body: some View {
        let l = looper, sel = l.engine.selected
        VStack(spacing: PanelView.gap) {
            PanelButton(tap: "Instrument", shift: "List", pageOn: l.page == .presets,
                        action: { l.shifted() ? l.togglePage(.presets) : l.nextInstrument() }) { icon(.keys) }
                .frame(height: sq)
            PanelButton(tap: "Kits", shift: "List", pageOn: l.page == .kits,
                        action: { l.shifted() ? l.togglePage(.kits) : l.nextKit() }) { icon(.pads) }
                .frame(height: sq)
            PanelButton(tap: "Plugins", pageOn: l.page == .synth, tint: l.isSynth(sel) && l.page != .synth ? SYNTH_COLOR : nil,
                        action: { l.synth() }) { icon(.synth) }
                .frame(height: sq)
            PanelButton(tap: "Audio", shift: "List", pageOn: l.page == .audio,
                        action: { l.shifted() ? l.togglePage(.audio) : l.nextAudio() }) { icon(.wave) }
                .frame(height: sq)
            PanelButton(tap: "MIDI", shift: "List", pageOn: l.page == .midi,
                        action: { l.shifted() ? l.togglePage(.midi) : l.nextMidi() }) { icon(.midi) }
                .frame(height: sq)
        }
    }
    private func icon(_ k: IconKind) -> some View { TypeIcon(kind: k, color: Theme.c(Theme.text)).equatable().frame(width: 28, height: 14).padding(.top, 4) }
}

struct RightColumn: View {
    @EnvironmentObject var looper: Looper
    let sq: CGFloat
    var body: some View {
        let l = looper, e = l.engine
        VStack(spacing: PanelView.gap) {
            JamButton().frame(height: sq)
            PanelButton(tap: "", pageOn: l.page == .settings, action: { l.togglePage(.settings) }) {
                Image(systemName: "gearshape.fill").font(.system(size: 24)).foregroundStyle(Theme.c(Theme.text))
            }.frame(height: sq)
            PanelButton(tap: "FX", shift: "Bypass", pageOn: l.page == .fx) { l.shifted() ? l.fxBypass() : l.togglePage(.fx) }
                .frame(height: sq)
            PanelButton(tap: "Record", tint: recTint, action: { l.record() }) {
                Circle().fill(Theme.c(e.rec == .idle ? (e.tracks[e.selected].loop != nil ? Theme.accent : "#4d5462") : Theme.rec))
                    .frame(width: 9, height: 9).padding(.top, 3)
            }.frame(height: sq)
            PanelButton(tap: "Play", tint: e.playing ? Theme.go : nil, action: { l.play() }) {
                Image(systemName: e.playing ? "stop.fill" : "play.fill").font(.system(size: 10))
                    .foregroundStyle(Theme.c(e.playing ? Theme.go : Theme.muted)).padding(.top, 3)
            }.frame(height: sq)
        }
    }
    private var recTint: String? {
        switch looper.engine.rec {
        case .idle: nil
        case .overdub: Theme.accent
        default: Theme.rec
        }
    }
}

/// Jam sits to the right of the track buttons, as track "0".
struct JamButton: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        let l = looper, e = l.engine
        Button { l.jamButton() } label: {
            ZStack(alignment: .topLeading) {
                Text("0").font(.mono(18, .semibold)).foregroundStyle(Theme.c(l.jam ? Theme.text : Theme.muted)).padding(.leading, 9).padding(.top, 6)
                LiveLight(shape: .dot(size: 9)) {
                    let fill = e.fillState()
                    if fill == "armed" || (fill == "playing" && e.fillHit()) { return NSColor(Color(hex: "#3ddc84")) }
                    return fill == "playing" ? NSColor(Color(hex: "#1f5f3c")) : nil
                }
                .frame(width: 9, height: 9)
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 11).padding(.top, 11)
                HStack(spacing: 5) {
                    Image(systemName: "music.note").font(.system(size: 10))
                    Text("Jam").font(.system(size: 13))
                }
                .foregroundStyle(Theme.c(l.jam ? Theme.text : Theme.muted))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 9).fill(l.jam ? mix(Theme.slate, 22, Theme.panel2) : Theme.c("#181b21")))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.c(l.jam ? Theme.slate : Theme.line), lineWidth: l.jam ? 2 : 1))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

// ---- track buttons ----------------------------------------------------------------------------------

struct TrackRow: View {
    @EnvironmentObject var looper: Looper
    let sq: CGFloat
    var body: some View {
        HStack(spacing: PanelView.gap) {
            ForEach(0..<Looper.trackCount, id: \.self) { t in
                TrackButton(t: t).frame(height: sq)
            }
        }
    }
}

struct TrackButton: View {
    @EnvironmentObject var looper: Looper
    let t: Int
    var body: some View {
        let l = looper, e = l.engine, d = l.inst(t), c = d.color
        let track = e.tracks[t]
        let selected = t == e.selected && !l.jam
        let audible = l.audio.audible(t)
        let bars = track.loop.map { Int($0.length / e.beatsPerBar) } ?? 0
        Button { l.select(t) } label: {
            ZStack(alignment: .topLeading) {
                Text("\(t + 1)").font(.mono(18, .semibold)).foregroundStyle(Theme.c(c)).opacity(audible ? 1 : 0.4)
                    .padding(.leading, 9).padding(.top, 6)
                HStack(spacing: 6) {
                    if l.audio.fx[t].anyOn {
                        Text("FX").font(.system(size: 9, weight: .bold)).tracking(0.5).foregroundStyle(Theme.c("#10141a"))
                            .padding(.horizontal, 4).padding(.vertical, 1).background(RoundedRectangle(cornerRadius: 4).fill(Theme.c("#a58af5")))
                    }
                    TrackDot(t: t, color: c, audible: audible)
                }
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 10).padding(.top, 8)
                GeometryReader { g in
                    TrackLive(t: t, color: c, kit: d.isDrums)
                        .frame(width: g.size.width - 18, height: max(0, g.size.height - 32 - 46))
                        .offset(x: 9, y: 32)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        TypeIcon(kind: d.kind.icon, color: Theme.c(c)).equatable().frame(width: 16, height: 8).opacity(0.9)
                        Text(l.nameOf(t)).font(.system(size: 13)).foregroundStyle(Theme.c(track.notes.isEmpty && track.clips.isEmpty ? Theme.muted : Theme.text))
                            .opacity(audible ? 1 : 0.4).lineLimit(1).truncationMode(.tail)
                    }
                    HStack {
                        Text(bars > 0 ? "\(bars) bar\(bars > 1 ? "s" : "")" : "—").font(.mono(11)).foregroundStyle(Theme.c(Theme.muted))
                        Spacer()
                        Text(["off": "Q off", "mid": "Q 32", "strong": "Q 16"][track.quant.rawValue]!).font(.mono(10, .semibold))
                            .foregroundStyle(Theme.c(track.quant == .off ? "#5d6574" : track.quant == .mid ? Theme.accent : Theme.go))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 9).fill(mix(c, selected ? 32 : 10, Theme.panel2)))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? Theme.c(c) : mix(c, 35, Theme.line), lineWidth: selected ? 2 : 1))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.c(Theme.rec), lineWidth: e.rec != .idle && e.recTrack == t ? 2 : 0).padding(-4))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// The parts of a track button that move with time: its mini roll, and its light while it sounds.
struct TrackLive: View {
    @EnvironmentObject var looper: Looper
    let t: Int
    let color: String
    let kit: Bool
    var body: some View {
        MiniRoll(engine: looper.engine, track: t, color: color, kit: kit)
    }
}

struct TrackDot: View {
    @EnvironmentObject var looper: Looper
    let t: Int
    let color: String
    let audible: Bool
    var body: some View {
        let l = looper, t = self.t, c = NSColor(Theme.c(color)), audible = self.audible
        LiveLight(shape: .dot(size: 8)) { audible && (!l.engine.loopSounding(t).isEmpty || !l.heldNotes(t).isEmpty) ? c : nil }
            .frame(width: 8, height: 8)
    }
}

// ---- the pad area: the Looper (mute, solo, roll) or a page ---------------------------------------------

struct PageArea: View {
    @EnvironmentObject var looper: Looper
    let sq: CGFloat
    var body: some View {
        let h = 4 * sq + 3 * PanelView.gap
        Group {
            if let e = looper.editor { EditorView(editor: e) }
            else {
                switch looper.page {
                case .looper: LooperPage(sq: sq)
                case .synth: SynthPage()
                case .fx: FxPage()
                case .presets: CardsView(cards: looper.instrumentCards)
                case .kits: CardsView(cards: looper.shiftDown ? looper.grooveCards : looper.kitCards)
                case .audio: CardsView(cards: looper.audioCards)
                case .midi: CardsView(cards: looper.midiCards)
                case .settings: SettingsPage(model: looper.settingsModel)
                }
            }
        }
        .frame(height: h)
    }
}

struct LooperPage: View {
    @EnvironmentObject var looper: Looper
    let sq: CGFloat
    var body: some View {
        let l = looper
        VStack(spacing: PanelView.gap) {
            VStack(spacing: 6) {
                pads(icon: "speaker.slash.fill", lit: { l.audio.mute[$0] }, color: Theme.accent) { l.mute($0) }
                pads(icon: "headphones", lit: { l.audio.solo[$0] }, color: Theme.go) { l.solo($0) }
            }.frame(height: sq)
            SequencerView().frame(maxHeight: .infinity)
        }
    }

    private func pads(icon: String, lit: @escaping (Int) -> Bool, color: String, act: @escaping (Int) -> Void) -> some View {
        HStack(spacing: PanelView.gap) {
            ForEach(0..<Looper.trackCount, id: \.self) { t in
                Button { act(t) } label: {
                    RoundedRectangle(cornerRadius: 7).fill(lit(t) ? Theme.c(color) : Theme.c(Theme.pad))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.c(Theme.line)))
                        .overlay(Image(systemName: icon).font(.system(size: 15)).foregroundStyle(Theme.c(lit(t) ? "#15181e" : "#636b7a")))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }
}

/// The selected track's sequencer: its name, instrument, octave, loop length, status, position, beat
/// dots, then its piano roll.
struct SequencerView: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        let l = looper, sel = l.engine.selected, d = l.inst(sel)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(l.jam ? "Jam" : "Track \(sel + 1)").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.c(Theme.text))
                InstrumentMenu()
                Text(octaveText).font(.mono(12)).foregroundStyle(Theme.c(Theme.muted))
                Spacer()
                SequencerStatus()
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(Theme.c("#13161b"))
            SequencerRoll()
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.c(Theme.line)))
        .overlay(alignment: .top) { Rectangle().fill(Theme.c(d.color)).frame(height: 2).clipShape(RoundedRectangle(cornerRadius: 9)) }
    }

    private var octaveText: String {
        let l = looper, sel = l.engine.selected, d = l.inst(sel)
        switch d.kind {
        case .audio: return "Input: \(d.input ?? "none")"
        case .midi: return "Out: \(d.output ?? "none") · ch \(d.channel) · Octave C\(l.octaves[sel])"
        case .kit: return ""
        default: return "Octave C\(l.octaves[sel])"
        }
    }
}

/// The sequencer's live readouts: loop length, status, bar.beat and the beat lights.
struct SequencerStatus: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        let l = looper, e = l.engine, sel = e.selected
        let view = e.view(sel), bpb = e.beatsPerBar
        let bars = Int(view.length / bpb)
        let b = e.beat()
        let beatIdx = e.playing && b >= 0 ? Int(b.truncatingRemainder(dividingBy: bpb)) : -1
        HStack(spacing: 12) {
            Text(bars > 0 ? "\(bars)-bar loop" : e.tracks[sel].notes.isEmpty ? "empty" : "recording…").font(.mono(12)).foregroundStyle(Theme.c(Theme.muted))
            Text(l.status()).font(.system(size: 12)).foregroundStyle(statusColor).lineLimit(1)
            Text(e.playing ? "\(Int(view.head / bpb) + 1).\(Int(view.head.truncatingRemainder(dividingBy: bpb)) + 1)" : "1.1")
                .font(.mono(14, .semibold)).foregroundStyle(Theme.c(Theme.text)).frame(minWidth: 34, alignment: .trailing)
            HStack(spacing: 5) {
                ForEach(0..<Int(bpb), id: \.self) { i in
                    Circle().fill(i == beatIdx ? Theme.c(i == 0 ? Theme.accent : Theme.text) : Theme.c(Theme.panel2))
                        .overlay(Circle().strokeBorder(Theme.c(Theme.line))).frame(width: 8, height: 8)
                }
            }
        }
    }
    private var statusColor: Color {
        switch looper.engine.rec {
        case .armed, .recording, .closing: Theme.c(Theme.rec)
        case .overdub: Theme.c(Theme.accent)
        case .idle: Theme.c(Theme.muted)
        }
    }
}

struct SequencerRoll: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        let l = looper, sel = l.engine.selected
        let e = l.engine
        RollView(view: e.view(sel), beatsPerBar: l.engine.beatsPerBar, rows: l.isAudio(sel) ? .audio : l.rows(sel), color: l.inst(sel).color, head: { [e] in
            let d = e.display()
            return (d.span > 0 ? d.head / d.span : 0, d.recording && e.rec != .idle && e.recTrack == e.selected)
        })
    }
}

/// The instrument menu for the selected track: plugins, instruments, kits, audio, MIDI.
struct InstrumentMenu: View {
    @EnvironmentObject var looper: Looper
    @Environment(\.snapshot) private var snapshot
    var body: some View {
        let l = looper, sel = l.engine.selected, d = l.inst(sel)
        if snapshot {
            Text(d.name).font(.system(size: 13)).foregroundStyle(Theme.c(d.color))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.c(Theme.panel2)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.c(Theme.line)))
        } else {
            menu
        }
    }

    private var menu: some View {
        let l = looper, sel = l.engine.selected, d = l.inst(sel)
        return Menu {
            section("Plugins", .synth)
            section("Instruments", .sampled)
            section("Kits", .kit)
            section("Audio", .audio)
            section("MIDI", .midi)
        } label: {
            Text(d.name).font(.system(size: 13)).foregroundStyle(Theme.c(d.color))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.c(Theme.panel2)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.c(Theme.line)))
    }

    @ViewBuilder private func section(_ title: String, _ kind: InstrumentKind) -> some View {
        let defs = looper.registry.all.filter { $0.kind == kind }
        if !defs.isEmpty {
            Section(title) {
                ForEach(defs, id: \.key) { d in
                    Button(d.name) { looper.instrument(looper.engine.selected, d.key) }
                }
            }
        }
    }
}

extension Looper {
    /// Vertical axis for a track's roll.
    func rows(_ t: Int) -> RollRows {
        if isDrums(t) {
            let names = inst(t).padShort
            return RollRows(key: "kit:" + names.joined(separator: ","), count: KIT.count, rowOf: kitPad, label: { i in i < names.count && !names[i].isEmpty ? names[i] : KIT[i].short },
                            major: { $0 == 0 || $0 == 8 }, black: { $0 >= 8 })
        }
        // Pitched: whole octaves covering what's recorded, plus the keyboard's octave on the selected track.
        var lo = Int.max, hi = Int.min
        for n in engine.tracks[t].notes { lo = min(lo, n.note); hi = max(hi, n.note) }
        if t == engine.selected || lo == Int.max { lo = min(lo, baseNote(t)); hi = max(hi, baseNote(t)) }
        lo = (lo / 12) * 12
        hi = (hi / 12) * 12 + 11
        let base = lo
        return RollRows(key: "pitch:\(lo)-\(hi)", count: hi - lo + 1, rowOf: { $0 >= base && $0 <= hi ? $0 - base : -1 },
                        label: { i in NOTE_NAMES[(base + i) % 12] + ((base + i) % 12 == 0 ? "\((base + i) / 12 - 1)" : "") },
                        major: { (base + $0) % 12 == 0 }, black: { isBlack((base + $0) % 12) })
    }
}
