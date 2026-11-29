import CoreMIDI
import Foundation

/// A page of cards on the Circuit's pads (Instruments, Kits, grooves, Audio, MIDI, Settings), or a
/// board's columns (FX, a plugin).
protocol PadPage: AnyObject {
    /// Per pad (0-31, row by row from the top left): its light, or nil for none.
    func padLights() -> [(on: Bool, current: Bool, code: Int)?]
    func padDown(_ pad: Int)
    func padUp(_ pad: Int)
}

/// The Novation Circuit Tracks (patched firmware) as the looper's control surface (circuit.js).
/// Protocol: docs/circuit-protocol.md. Inputs arrive on channel 15; lights go out as SysEx F0 7D.
final class Circuit {
    // The buttons (their ids in the protocol). The sound sources go down the left column:
    // Instruments, Kits, Plugins, Audio, MIDI. Jam is the Patterns button, right of the track buttons.
    enum B {
        static let preset = 8, kits = 9, synth = 10, audio = 11, midi = 12, jam = 13, settings = 14, fx = 15, scales = 18
        static let undo = 24, save = 25, open = 26, quant = 21, record = 16, play = 17, octDown = 19, octUp = 20, tempo = 22
        static let clearTrack = 23, shift = 27
    }
    static let trackButtons = 0..<8
    static let nLeds = 69
    static func ledBtn(_ id: Int) -> Int { 32 + id }
    static let knobLed = 60

    // Novation palette codes.
    enum C {
        static let off = 0, white = 0x01, dim = 0x02, red = 0x53, dimRed = 0x54, green = 0x17, amber = 0x2B
    }
    static let quantCode: [Quant: Int] = [.off: C.red, .mid: C.amber, .strong: C.green]

    // Pads 0-31, so column = track. Track view: row 1 mute, row 2 solo, rows 3-4 a 16-step view of
    // the bar. Note mode: two octaves (rows 1-2 upper, 3-4 lower; black keys above white), or on a
    // drum track mute / solo then the 16-pad kit.
    static let muteRow = 0, soloRow = 8, stepRow = 16
    static let white = [0, 2, 4, 5, 7, 9, 11, 12]
    static let black: [Int: Int] = [1: 1, 2: 3, 4: 6, 5: 8, 6: 10]
    static func kitPadAt(_ p: Int) -> Int? { p >= 24 ? p - 24 : p >= 16 ? p - 8 : nil }
    static func noteModeSemitone(_ p: Int) -> Int? {
        let row = p >> 3, col = p & 7
        guard let s = row % 2 == 1 ? white[col] : black[col] else { return nil }
        return s + (row < 2 ? 12 : 0)
    }

    private unowned let looper: Looper
    private let midi: MIDI
    private var out: MIDIEndpointRef?
    private var inName: String?
    private var lastFrame: [Int] = []
    private var lastBright: [Int] = []
    private var shift = false
    private var tempoHeld = false, tempoTurned = false
    /// The master filter knob's position, 0-255 (see filterReport), and its last 7-bit report.
    private var filterPos: Int?
    private var filterRaw = 0
    private var knobFilter: Double?
    private var filterWaiting = false
    private var timer: Timer?
    private var settingsTurn = 0

    init(looper: Looper, midi: MIDI) {
        self.looper = looper
        self.midi = midi
        pick()
        let t = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in self?.sendLights() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    static func isCircuit(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.contains("circuit tracks") && !n.contains("boot")
    }

    /// Find it (again, when something's plugged in or out).
    func pick() {
        inName = midi.sources.first { Self.isCircuit($0.name) }?.name
        out = midi.destinations.first { Self.isCircuit($0.name) }?.ref
        lastFrame = []
        lastBright = []
        let on = inName != nil && out != nil
        if looper.circuitConnected != on {
            looper.circuitConnected = on
            Log.info("Circuit \(on ? "connected" : "not found")")
        }
    }

    // ---- input ------------------------------------------------------------------------------------

    /// A message from the Circuit's MIDI input.
    func receive(_ m: [UInt8]) {
        guard m.count >= 3 else { return }
        let s = m[0], a = Int(m[1]), b = Int(m[2])
        if looper.dialog != nil { return dialogInput(s, a, b) }
        if s == 0x9E { return padDown(a, b) }
        if s == 0x8E {
            looper.padPage?.padUp(a)
            return looper.release("circuit\(a)")
        }
        guard s == 0xBE, a != 100 else { return }          // 100 = the firmware's health report
        if a >= 20 && a < 48 { return b > 0 ? buttonDown(a - 20) : buttonUp(a - 20) }
        if a >= 1 && a <= 8 { return knob(a - 1, b >= 64 ? b - 128 : b) }
        if a == 10 { return looper.setMasterVolume(Double(b) / 127) }   // master volume (absolute)
        if a == 9 { return looper.page == .settings ? settingsKnob(b) : filterKnob(b) }
    }

    /// A project screen is up: only the master filter knob and Octave ▲ ▼ (move), Play (choose) and
    /// Open (close) do anything.
    private var dialogTurn = 0
    private func dialogInput(_ s: UInt8, _ a: Int, _ b: Int) {
        if s == 0xBE && a == 9 {
            dialogTurn += filterReport(b).d
            while abs(dialogTurn) >= 2 { looper.dialogMove(dialogTurn > 0 ? 1 : -1); dialogTurn -= dialogTurn > 0 ? 2 : -2 }
            return
        }
        guard s == 0xBE, a >= 20, a < 48, b > 0 else { return }
        switch a - 20 {
        case B.octUp: looper.dialogMove(-1)
        case B.octDown: looper.dialogMove(1)
        case B.play: looper.dialogChoose()
        case B.open: looper.dialog = nil
        default: break
        }
    }

    private func padDown(_ p: Int, _ vel: Int) {
        let l = looper, sel = l.engine.selected
        if let page = l.padPage { return page.padDown(p) }
        if l.notePanel {
            let s = l.isDrums(sel) ? Self.kitPadAt(p) : Self.noteModeSemitone(p)
            if let s { return l.press("circuit\(p)", s, vel: max(1, vel)) }
            if !l.isDrums(sel) { return }                  // drum tracks: rows 1-2 stay mute / solo
        }
        if p < Self.soloRow { return l.mute(p - Self.muteRow) }
        if p < Self.stepRow { return l.solo(p - Self.soloRow) }
    }

    private func buttonDown(_ id: Int) {
        let l = looper
        // The instrument maker: Play starts or stops sampling, Record saves.
        if let d = l.editorDraft, id == B.play || id == B.record {
            if id == B.play { d.toggleRun() } else { d.save() }
            return
        }
        if id == B.shift { shift = true; l.circuitShift = true; l.objectWillChange.send(); return }
        if l.page == .settings && settingsButton(id) { return }
        if Self.trackButtons.contains(id) { return l.select(id) }
        switch id {
        case B.scales: l.notePanel.toggle()                               // Note mode (the playing panel)
        case B.quant: l.quant()
        case B.play: l.play()
        case B.record: l.record()
        case B.octDown: shift ? l.transpose(-1) : l.octave(-1)             // Shift: move the track's notes
        case B.octUp: shift ? l.transpose(1) : l.octave(1)
        case B.tempo: tempoHeld = true; tempoTurned = false; l.holding = "tempo"
        case B.preset: l.soundButton(.sampled, back: shift)               // the sound buttons
        case B.kits: l.soundButton(.kit, back: shift)
        case B.synth: l.soundButton(.synth, back: shift)                   // Plugins
        case B.audio: l.soundButton(.audio, back: shift)
        case B.midi: l.soundButton(.midi, back: shift)
        case B.fx: shift ? l.fxBypass() : l.togglePage(.fx)
        case B.save: shift ? l.saveTemplate() : l.save()
        case B.open: shift ? l.newProject() : l.openProject()
        case B.settings: l.togglePage(.settings)
        case B.clearTrack: shift ? l.trimTrack() : l.clearTrack()
        case B.undo: shift ? l.redo() : l.undo()
        case B.jam: l.jamButton()
        default: break
        }
    }

    private func buttonUp(_ id: Int) {
        if id == B.shift { shift = false; looper.circuitShift = false; looper.objectWillChange.send() }
        if id == B.tempo {
            if !tempoTurned { looper.toggleClick() }
            tempoHeld = false
            looper.holding = nil
        }
    }

    private func knob(_ k: Int, _ delta: Int) {
        let l = looper
        if let d = l.editorDraft { return d.nudge(k, Double(delta)) }   // the instrument maker's eight settings
        if let board = l.knobBoard { return l.nudgeBoard(board, k, Double(delta)) }
        if shift { return l.setPan(k, l.audio.pan[k] + Double(delta) * 0.03) }     // Shift: left-right position
        l.setVolume(k, l.audio.vol[k] + Double(delta) * 0.02)                       // the knob above each track
    }

    /// A report from the master filter knob: its position 0-255, the change since the last one,
    /// and the position before (nil: the first report). Its value runs 0-255 (the detent at 128),
    /// but the firmware sends only the low 7 bits, so the top bit is followed from the movement: a
    /// step between 127 and 0 crosses the middle. The first report is taken to be near the
    /// detent; if that was the wrong half, the first crossing of the middle shows it (the position
    /// would leave 0-255) and puts it right.
    private func filterReport(_ b: Int) -> (pos: Int, d: Int, prev: Int?) {
        guard let prev = filterPos else {
            let pos = b < 64 ? 128 + b : b
            filterPos = pos
            filterRaw = b
            return (pos, 0, nil)
        }
        var d = b - filterRaw
        if d > 63 { d -= 128 } else if d < -64 { d += 128 }
        var pos = prev + d
        if pos > 255 { pos -= 128 } else if pos < 0 { pos += 128 }
        filterPos = pos
        filterRaw = b
        return (pos, d, prev)
    }

    /// The master filter knob: the filter follows its position, so the centre detent is "off". With
    /// Shift it turns the click level, with Tempo held the tempo (Shift too: swing). After those (or
    /// the filter moved on screen) the filter picks up only once the knob comes round to it, or
    /// straight away in the detent, which is always "off".
    private func filterKnob(_ b: Int) {
        let l = looper
        let (pos, d, prev) = filterReport(b)
        if tempoHeld {
            if d != 0 { shift ? l.swing(Double(d)) : l.tempo(Double(d)); tempoTurned = true; knobFilter = nil }
            return
        }
        if shift {
            knobFilter = nil
            if prev == nil || pos == 0 || pos == 255 { return l.setClickLevel(Double(pos) / 255) }
            if d != 0 { l.setClickLevel(l.levels.click + Double(d) / 255) }
            return
        }
        // In its detent the knob always means "off", whatever the filter was doing (it may jump).
        let detent = abs(Double(pos) - 128) <= 4
        if let prev, knobFilter != l.levels.filter, !detent {
            let at = l.levels.filter * 255
            if abs(Double(pos) - at) > 4 && (Double(prev) - at) * (Double(pos) - at) > 0 {   // not reached yet
                if !filterWaiting { Log.info("filter knob at \(pos) waits for the filter at \(Int(at.rounded()))") }
                filterWaiting = true
                return
            }
        }
        if filterWaiting { Log.info("filter knob picked up at \(pos)\(detent ? " (detent)" : "")") }
        filterWaiting = false
        l.setFilter(detent ? 0.5 : Double(pos) / 255)
        knobFilter = l.levels.filter
    }

    // Settings (the cog): the master filter knob moves through its list, a step per 2 positions;
    // the track buttons pick its page, Octave ▲ ▼ move, Play picks, Clear deletes.
    private func settingsKnob(_ b: Int) {
        settingsTurn += filterReport(b).d
        while abs(settingsTurn) >= 2 {
            looper.settingsMove(settingsTurn > 0 ? 1 : -1)
            settingsTurn -= settingsTurn > 0 ? 2 : -2
        }
    }
    private func settingsButton(_ id: Int) -> Bool {
        let l = looper
        if Self.trackButtons.contains(id) { l.settingsPage = id; return true }
        switch id {
        case B.octUp: l.settingsMove(-1)
        case B.octDown: l.settingsMove(1)
        case B.play: l.settingsEnter()
        case B.clearTrack: l.settingsDelete()
        default: return false
        }
        return true
    }

    // ---- lights -----------------------------------------------------------------------------------

    private func code(_ key: String) -> Int { looper.registry[key]?.code ?? C.white }

    private func frame() -> [Int] {
        let l = looper, e = l.engine, sel = e.selected
        var f = [Int](repeating: C.off, count: Self.nLeds)
        let led = Self.ledBtn
        if l.dialog != nil {                                   // a project screen: just its controls
            f[led(B.octUp)] = C.white
            f[led(B.octDown)] = C.white
            f[led(B.play)] = C.green
            f[led(B.open)] = C.dim
            f[Self.knobLed + 8] = C.white
            return f
        }
        if l.page == .settings { return settingsLights(&f) }
        let blink = Int(Date().timeIntervalSince1970 * 4) % 2 == 0
        let instCode = { (t: Int) in self.code(l.audio.instruments[t]) }

        for t in Self.trackButtons { f[led(t)] = t == sel && !l.jam ? C.white : instCode(t) }
        let fill = e.fillState()
        f[led(B.jam)] = fill == "armed" || (fill == "playing" && e.fillHit()) ? C.green : l.jam ? C.amber : C.dim
        f[led(B.quant)] = Self.quantCode[e.tracks[sel].quant]!
        // The sound buttons: white while showing its page, the track's colour on a track of its kind.
        let kind = l.inst(sel).kind
        for (b, k) in [(B.preset, InstrumentKind.sampled), (B.kits, .kit), (B.synth, .synth), (B.audio, .audio), (B.midi, .midi)] {
            f[led(b)] = kind != k ? C.dim : l.page == .sound ? C.white : instCode(sel)
        }
        f[led(B.fx)] = l.page == .fx ? C.white : C.dim
        f[led(B.save)] = l.dirty ? C.white : C.dim
        f[led(B.open)] = C.dim
        f[led(B.scales)] = l.notePanel ? C.white : C.dim
        f[led(B.play)] = e.playing ? C.green : C.dim
        switch e.rec {
        case .idle: f[led(B.record)] = e.tracks[sel].loop != nil ? C.dim : C.off   // dim: Record would overdub
        case .armed: f[led(B.record)] = blink ? C.red : C.off
        case .recording: f[led(B.record)] = C.red
        case .closing: f[led(B.record)] = blink ? C.red : C.dimRed
        case .overdub: f[led(B.record)] = C.amber
        }
        f[led(B.undo)] = (shift ? e.canRedo() : !e.isEmpty()) ? C.white : C.off
        let tr = e.tracks[sel]
        f[led(B.clearTrack)] = (shift ? e.trimLength(sel) > 0 : !(tr.notes.isEmpty && tr.clips.isEmpty)) ? C.white : C.off
        f[led(B.settings)] = C.dim
        let b = e.beat()
        let onBeat = e.playing && b >= 0 && b.truncatingRemainder(dividingBy: 1) < 0.15
        f[led(B.tempo)] = tempoHeld ? C.white : e.click ? (onBeat ? C.white : C.dim) : C.off
        f[led(B.octDown)] = (shift ? l.canTranspose : !l.isDrums(sel)) ? C.white : C.off
        f[led(B.octUp)] = f[led(B.octDown)]
        f[led(B.shift)] = shift ? C.white : C.dim

        // Knobs: the track's colour (brightness = volume, sent separately); on a board, its columns.
        let codes = l.editorDraft != nil ? Array(repeating: C.amber, count: 8) : l.knobBoard?.codes
        for t in 0..<8 { f[Self.knobLed + t] = codes?[t] ?? (l.audio.vol[t] > 0 ? instCode(t) : C.off) }
        f[Self.knobLed + 8] = tempoHeld ? (shift ? C.amber : C.white) : l.levels.filter != 0.5 ? C.white : C.off

        if let page = l.padPage { pageLights(&f, page) }
        else if l.notePanel && l.isDrums(sel) { kitLights(&f, sel, instCode(sel)) }
        else if l.notePanel { noteLights(&f, sel, instCode(sel)) }
        else { trackLights(&f, sel, instCode(sel)) }
        return f
    }

    private func settingsLights(_ f: inout [Int]) -> [Int] {
        let l = looper, led = Self.ledBtn
        for t in Self.trackButtons { f[led(t)] = t == l.settingsPage ? C.white : t < l.settingsPageCount ? C.dim : C.off }
        f[led(B.settings)] = C.white
        f[led(B.octUp)] = C.white
        f[led(B.octDown)] = C.white
        f[led(B.play)] = C.green
        f[led(B.clearTrack)] = l.settingsCanDelete ? C.white : C.off
        f[led(B.save)] = C.dim
        f[led(B.open)] = C.dim
        f[led(B.shift)] = shift ? C.white : C.dim
        f[Self.knobLed + 8] = C.white
        if let page = l.padPage { pageLights(&f, page) }
        return f
    }

    private func pageLights(_ f: inout [Int], _ page: PadPage) {
        for (i, c) in page.padLights().enumerated() where i < 32 {
            if let c { f[i] = c.current ? C.white : c.on ? c.code : C.dim }
        }
    }

    private func mixLights(_ f: inout [Int]) {
        for t in 0..<8 {
            f[Self.muteRow + t] = looper.audio.mute[t] ? C.red : C.dim
            f[Self.soloRow + t] = looper.audio.solo[t] ? C.green : C.dim
        }
    }

    /// Step view: the bar the playhead is in, 16 steps. Beats dim, note starts in the track's colour.
    private func trackLights(_ f: inout [Int], _ sel: Int, _ code: Int) {
        mixLights(&f)
        let e = looper.engine, view = e.view(sel), bpb = e.beatsPerBar
        let stepLen = bpb / 16
        let running = e.playing || e.rec == .armed
        let base = running ? (view.head / bpb).rounded(.down) * bpb : 0
        for i in stride(from: 0, to: 16, by: 4) { f[Self.stepRow + i] = C.dim }
        for n in view.notes {
            let i = Int(((n.start - base) / stepLen + 1e-6).rounded(.down))
            if i >= 0 && i < 16 { f[Self.stepRow + i] = code }
        }
        if running {
            let i = min(15, Int(((view.head - base) / stepLen).rounded(.down)))
            if i >= 0 { f[Self.stepRow + i] = view.recording ? C.red : C.white }
        }
    }

    private func kitLights(_ f: inout [Int], _ sel: Int, _ code: Int) {
        mixLights(&f)
        let sounding = Set((Array(looper.engine.loopSounding(sel)) + looper.heldNotes(sel)).map(kitPad))
        for p in 16..<32 { f[p] = sounding.contains(Self.kitPadAt(p)!) ? C.white : code }
    }

    private func noteLights(_ f: inout [Int], _ sel: Int, _ code: Int) {
        let sounding = looper.engine.loopSounding(sel).union(looper.heldNotes(sel))
        for p in 0..<32 {
            guard let s = Self.noteModeSemitone(p) else { continue }
            f[p] = sounding.contains(looper.noteFor(sel, s)) ? C.white : isBlack(s % 12) ? C.dim : code
        }
    }

    private func sendLights() {
        guard let out else { return }
        let f = frame()
        if f != lastFrame {
            lastFrame = f
            midi.send([0xF0, 0x7D, 0x02, 0x00] + f.map { UInt8($0 & 0x7F) } + [0xF7], to: out)
        }
        // Knob brightness (LOOP05): each control's value on a board, else the track's gain.
        let b: [Int]
        if let d = looper.editorDraft { b = (0..<8).map { Int((d.fraction($0) * 126).rounded()) } + [127] }
        else if let board = looper.knobBoard { b = board.values.map { Int(($0 * 126).rounded()) } + [127] }
        else { b = looper.audio.vol.map { Int((127 * $0 * $0).rounded()) } + [127] }
        if b != lastBright {
            lastBright = b
            midi.send([0xF0, 0x7D, 0x03, UInt8(Self.knobLed)] + b.map { UInt8(min(127, max(0, $0))) } + [0xF7], to: out)
        }
    }
}
