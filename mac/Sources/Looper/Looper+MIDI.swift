import CoreMIDI
import Foundation

/// A board's columns on the Circuit's pads.
final class BoardPads: PadPage {
    let board: Board
    unowned let looper: Looper
    init(board: Board, looper: Looper) { self.board = board; self.looper = looper }
    func padLights() -> [(on: Bool, current: Bool, code: Int)?] { board.padState(shift: looper.shiftDown).map { Optional($0) } }
    func padDown(_ pad: Int) {
        board.padPress(pad, shift: looper.shiftDown)
        looper.objectWillChange.send()
    }
    func padUp(_ pad: Int) {
        board.padRelease(pad)
        looper.objectWillChange.send()
    }
}

/// Where MIDI keyboards play from (Settings › MIDI): every input or one, every channel or one.
struct MidiInSettings: Codable {
    var input: String?
    var channel = 0                          // 1-16, 0 = omni
}

extension Looper {
    func startMIDI() {
        let midi = MIDI()
        self.midi = midi
        let circuit = Circuit(looper: self, midi: midi)
        self.circuit = circuit
        midi.onChange = { [weak self] in self?.circuit?.pick() }
        midi.onMessage = { [weak self] bytes, source in self?.midiMessage(bytes, source) }
        audio.midiOut = { [weak self] t, note, vel, at in self?.sendMidiNote(t, note, vel, at) }
        audio.midiCancel = { [weak self] in self?.cancelMidi() }
        loadMidiInstruments()
    }

    var padPage: PadPage? {
        if let b = knobBoard { return boardPads(b) }
        return cardPage
    }

    private func boardPads(_ b: Board) -> PadPage {
        if let cached = boardPadCache, cached.board === b { return cached }
        let p = BoardPads(board: b, looper: self)
        boardPadCache = p
        return p
    }

    /// The Circuit's knob over a board's column.
    func nudgeBoard(_ b: Board, _ col: Int, _ delta: Double) {
        b.nudge(col, delta, acc: &boardAcc)
        objectWillChange.send()
    }

    // ---- MIDI in ------------------------------------------------------------------------------------

    private func midiMessage(_ m: [UInt8], _ source: String) {
        midiMonitor?(m, source)
        if Circuit.isCircuit(source) { circuit?.receive(m); return }
        guard let s = m.first, whyIgnored(source, s) == nil else { return }
        let type = s & 0xF0
        if type == 0x90 && m.count >= 3 { keyboardNote(Int(m[1]), Int(m[2]), source) }      // velocity 0 = note off
        else if type == 0x80 && m.count >= 3 { keyboardNote(Int(m[1]), 0, source) }
        else if type == 0xB0 && m.count >= 3 && m[1] == 64 { keyboardSustain(m[2] >= 64) }
    }

    /// Why a message from `port` isn't played (nil: it is). Also for the Monitor.
    func whyIgnored(_ port: String, _ status: UInt8) -> String? {
        if Circuit.isCircuit(port) { return "the Circuit: controls" }
        if registry.all.contains(where: { $0.kind == .midi && $0.output == port }) { return "the looper sends here" }
        let own = isMidi(engine.selected) && inst(engine.selected).input == port
        if let input = midiIn.input, port != input && !own { return "not the MIDI input" }
        if midiIn.channel > 0 && status < 0xF0 && Int(status & 0x0F) + 1 != midiIn.channel { return "not channel \(midiIn.channel)" }
        return nil
    }

    /// The sustain pedal holds notes like a piano: a key let go while it's down keeps sounding (and is
    /// recorded that long) until the pedal comes up.
    private func keyboardNote(_ note: Int, _ vel: Int, _ port: String) {
        let src = "midi:\(note)"
        if vel == 0 {
            if sustain && pressed[src] != nil { sustained.insert(src) } else { release(src) }
            return
        }
        sustained.remove(src)
        release(src)                                         // the same key again: restart it
        if jam { return }
        let t = engine.selected
        if isAudio(t) { return }
        if isMidi(t), let own = inst(t).input, own != port { return }   // only its own keyboard plays it
        pressNote(src, note, vel: vel)
    }

    private func keyboardSustain(_ down: Bool) {
        sustain = down
        if down { return }
        for src in sustained { release(src) }
        sustained.removeAll()
    }

    // ---- MIDI instruments out -------------------------------------------------------------------------

    private static let midiColors = ["#6aa8f0", "#a58af5", "#f08ad0", "#5fd0e0", "#9ad06a", "#f0b06a"]

    /// A MIDI instrument: a named external instrument played over MIDI (an output and a channel, and
    /// optionally its own keyboard). Kept on this Mac.
    @discardableResult
    func registerMidiInstrument(name: String, output: String?, channel: Int, input: String?) -> String {
        let key = "midi:\(name)"
        let d = registry[key] ?? InstrumentDef(key: key, name: name, color: colorFor(name, Self.midiColors, seed: 5), kind: .midi, octave: 4)
        d.output = output
        d.channel = max(1, min(16, channel))
        d.input = input
        registry.add(d)
        if midiOn[key] == nil { midiOn[key] = true }
        return key
    }

    func saveMidiInstruments() {
        let list = registry.all.filter { $0.kind == .midi }.map { ["name": $0.name, "output": $0.output ?? "", "channel": $0.channel, "input": $0.input ?? ""] as [String: Any] }
        UserDefaults.standard.set(list, forKey: "midiInstruments")
    }

    private func loadMidiInstruments() {
        for m in UserDefaults.standard.array(forKey: "midiInstruments") as? [[String: Any]] ?? [] {
            guard let name = m["name"] as? String else { continue }
            let o = m["output"] as? String, i = m["input"] as? String
            registerMidiInstrument(name: name, output: o?.isEmpty == false ? o : nil, channel: m["channel"] as? Int ?? 1, input: i?.isEmpty == false ? i : nil)
        }
    }

    /// A note for a MIDI track, at an audio-clock time (nil: now). Muted tracks stay silent; the track's
    /// volume scales the velocity (unity = as played).
    private func sendMidiNote(_ t: Int, _ note: Int, _ vel: Int, _ at: Double?) {
        let d = inst(t)
        guard let midi, let name = d.output, let dest = midi.destination(name) else { return }
        let ch = UInt8((d.channel - 1) & 15)
        let when: MIDITimeStamp = at.map { audio.midiTime($0) } ?? 0
        let key = "\(name)|\(ch)|\(note)"
        if vel > 0 {
            if !audio.audible(t) { return }
            let v = max(1, min(127, Int((Double(vel) * min(1.25, audio.vol[t] / 0.8)).rounded())))
            midi.send([0x90 | ch, UInt8(note), UInt8(v)], to: dest, at: when)
            midiSounding[key] = (dest, ch, note)
        } else {
            midi.send([0x80 | ch, UInt8(note), 0], to: dest, at: when)
            if at == nil { midiSounding[key] = nil }
        }
    }

    /// Stop: drop what was scheduled and let go of every note still on.
    private func cancelMidi() {
        guard let midi else { return }
        for (_, n) in midiSounding {
            midi.flush(n.dest)
            midi.send([0x80 | n.ch, UInt8(n.note), 0], to: n.dest)
        }
        midiSounding.removeAll()
    }
}
