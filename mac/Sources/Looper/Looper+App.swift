import AppKit
import Foundation
import ZerkitCore

private var boards: [ObjectIdentifier: (SynthBoard, FxBoard)] = [:]

extension Looper {
    var synthBoard: SynthBoard { boardsFor().0 }
    var fxBoard: FxBoard { boardsFor().1 }
    private func boardsFor() -> (SynthBoard, FxBoard) {
        if let b = boards[ObjectIdentifier(self)] { return b }
        let b = (SynthBoard(looper: self), FxBoard(looper: self))
        boards[ObjectIdentifier(self)] = b
        return b
    }

    func fxBypass() { fxBoard.bypass() }

    /// The board the Circuit's 8 knobs turn on the open page (FX, a plugin), if any.
    var knobBoard: Board? {
        if page == .fx { return fxBoard }
        if page == .sound && isSynth(engine.selected) { return synthBoard }
        return nil
    }

    /// A groove on the selected track: its kit, notes and fill, and the tempo and swing it was played
    /// at; the click goes off. Stopped, it starts playing.
    func groove(_ g: Groove) {
        jam = false
        let t = engine.selected
        if isAudio(t) { return showToast("Grooves go on a kit track", warn: true) }
        if engine.rec != .idle && engine.recTrack == t { return }
        if registry["kit:\(g.kit)"] != nil { instrument(t, "kit:\(g.kit)") }
        engine.setTempo(g.bpm)
        engine.setSwing(g.swing)
        engine.click = false
        engine.loadGroove(t, name: g.name, notes: g.notes, fill: g.fill, bars: g.bars)
        if !engine.playing { play() }
    }

    // ---- launch options (snapshots and tests) ---------------------------------------------------

    func applyLaunchOptions() {
        if LaunchOptions.flag("--demo") { loadDemo() }
        if let t = LaunchOptions.value("--track").flatMap(Int.init), t >= 1, t <= Self.trackCount { engine.select(t - 1) }
        if let p = LaunchOptions.value("--page") {          // looper, sound, fx, settings, or synth
            if p == "synth" && !isSynth(engine.selected) { instrument(engine.selected, SYNTH_KEY) }
            page = Page(rawValue: p) ?? (p == "synth" ? .sound : page)
        }
        if let n = LaunchOptions.value("--settings").flatMap(Int.init) { settingsPage = n }
        if LaunchOptions.flag("--keys") { notePanel = true }
        if LaunchOptions.flag("--shift") { shiftLatch = true }
        if let preset = LaunchOptions.value("--synth-preset").flatMap(Int.init) { synthBoard.preset(preset) }
        if let n = LaunchOptions.value("--open") { session.open(n) }
        if let n = LaunchOptions.value("--save-as") { session.write(n) }
        if LaunchOptions.flag("--open-list") { session.openList() }
        if LaunchOptions.flag("--play") { play() }
        if let path = LaunchOptions.value("--capture") {
            let secs = Double(LaunchOptions.value("--capture-seconds") ?? "") ?? 4
            audio.capture(to: path, seconds: secs) { if LaunchOptions.flag("--quit") { exit(0) } }
        }
    }

    /// A few loops, as if played in: a piano part, a bass line, a synth arpeggio and a groove.
    func loadDemo() {
        func part(_ t: Int, bars: Int, _ notes: [(Double, Int, Double)]) {
            let tr = engine.tracks[t]
            tr.notes = notes.map { Note(track: t, note: $0.1, vel: 96, start: $0.0, dur: $0.2, pressed: 0, kind: .take, pass: 1) }
            tr.loop = Loop(origin: 0, length: Double(bars) * engine.beatsPerBar, playFrom: 0)
        }
        part(0, bars: 2, [(0, 60, 1.8), (0, 64, 1.8), (0, 67, 1.8), (2, 62, 1.8), (2, 65, 1.8), (2, 69, 1.8),
                          (4, 59, 1.8), (4, 62, 1.8), (4, 67, 1.8), (6, 60, 1.8), (6, 64, 1.8), (6, 67, 1.8)])
        part(1, bars: 2, [(0, 36, 0.9), (1, 43, 0.4), (1.5, 36, 0.4), (2, 38, 0.9), (3, 41, 0.9), (4, 43, 0.9), (5, 38, 0.4),
                          (5.5, 43, 0.4), (6, 36, 1.8)])
        instrument(2, SYNTH_KEY)
        engine.select(2)
        synthBoard.preset(8 + 2)
        part(2, bars: 1, (0..<8).map { (Double($0) * 0.5, [72, 76, 79, 84, 79, 76, 72, 67][$0], 0.4) })
        if let g = Groove.all.first {
            engine.select(4)
            groove(g)
            engine.stop()
        }
        engine.select(0)
        engine.restore(pass: 2, bpm: engine.bpm, swing: engine.swing, click: true)
    }
}
