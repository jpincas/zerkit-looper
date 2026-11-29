import Foundation

// Headless tests for the looper's logic (Engine.swift, the port of engine.js), on a fake clock:
//   scripts/mac.sh test     (builds with ./build.sh test, runs .build/tests/ZerkitTests)

/// An `out` that records what the engine asks for, on a clock the test moves.
final class FakeOut: LooperOut {
    var t = 0.0
    var live: [(track: Int, note: Int, on: Bool)] = []
    var played: [(track: Int, note: Int, on: Double, off: Double)] = []
    var clicks: [(Double, Bool)] = []
    var cancels = 0
    func now() -> Double { t }
    func noteOn(_ track: Int, _ note: Int, _ vel: Int) { live.append((track, note, true)) }
    func noteOff(_ track: Int, _ note: Int) { live.append((track, note, false)) }
    func playNote(_ track: Int, _ note: Int, _ vel: Int, _ on: Double, _ off: Double) { played.append((track, note, on, off)) }
    func playClip(_ track: Int, _ clip: Clip, _ when: Double, _ offset: Double) {}
    func click(_ time: Double, _ accent: Bool) { clicks.append((time, accent)) }
    func cancelScheduled() { cancels += 1 }
}

private var failures = 0
private func check(_ ok: Bool, _ what: String, file: String = #file, line: Int = #line) {
    if !ok { failures += 1; print("  FAIL \((file as NSString).lastPathComponent):\(line): \(what)") }
}
private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-6) -> Bool { abs(a - b) < eps }

/// 120 BPM: a beat is half a second.
private func make(_ tracks: Int = 4) -> (Engine, FakeOut) {
    let out = FakeOut()
    let e = Engine(out: out, trackCount: tracks)
    e.bpm = 120
    return (e, out)
}
private func at(_ out: FakeOut, beat: Double) { out.t = beat * 0.5 }

/// Run the scheduler from now until `seconds` later, a tick every 10 ms.
private func run(_ e: Engine, _ out: FakeOut, for seconds: Double) {
    let end = out.t + seconds
    while out.t < end { e.tick(); out.t += 0.01 }
}

private let tests: [(String, () -> Void)] = [
    ("a take starts on the first note and closes on the bar line", {
        let (e, out) = make()
        e.select(0)
        e.toggleRecord()
        check(e.rec == .armed, "armed")
        e.noteOn(0, 60)                                  // starts the transport, on beat 1
        check(e.playing, "playing")
        check(e.rec == .recording, "recording")
        at(out, beat: 1); e.noteOff(0, 60)
        at(out, beat: 5.5); e.noteOn(0, 64); at(out, beat: 6); e.noteOff(0, 64)
        at(out, beat: 6.2); e.toggleRecord()             // closes at the end of bar 2
        check(e.rec == .closing, "closing")
        check(e.tracks[0].loop?.length == 8, "two bars long: \(String(describing: e.tracks[0].loop?.length))")
        at(out, beat: 8.01); e.tick()
        check(e.rec == .idle, "idle after the bar line")
        let starts = e.tracks[0].notes.map(\.start).sorted()
        check(starts.count == 2 && near(starts[0], 0) && near(starts[1], 5.5), "note starts \(starts)")
    }),
    ("a first note just before a bar line starts the take on it", {
        let (e, out) = make()
        e.select(0)
        e.start(lead: 0)
        at(out, beat: 3.8)
        e.toggleRecord()
        e.noteOn(0, 60)
        check(near(e.recStart, 4), "starts at beat 5: \(e.recStart)")
    }),
    ("the loop plays back where it was recorded, every time round", {
        let (e, out) = make()
        e.select(0)
        e.toggleRecord()
        e.noteOn(0, 60); at(out, beat: 0.5); e.noteOff(0, 60)
        at(out, beat: 2); e.noteOn(0, 62); at(out, beat: 2.5); e.noteOff(0, 62)
        at(out, beat: 3); e.toggleRecord()               // a one-bar loop
        run(e, out, for: 6)                              // three bars at 120
        let ons = out.played.filter { $0.track == 0 }.map { ($0.note, $0.on) }
        // The first pass was played live: the loop plays from bar 2 (beat 4 = 2 s).
        let c60 = ons.filter { $0.0 == 60 }.map(\.1), c62 = ons.filter { $0.0 == 62 }.map(\.1)
        check(c60.count >= 2 && near(c60[0], 2) && near(c60[1], 4), "C4 at 2 s and 4 s: \(c60)")
        check(c62.count >= 2 && near(c62[0], 3) && near(c62[1], 5), "D4 at 3 s and 5 s: \(c62)")
    }),
    ("tracks keep their own lengths, all in time", {
        let (e, out) = make()
        e.tracks[0].notes = [Note(track: 0, note: 36, vel: 100, start: 0, dur: 0.1, pressed: 0, kind: .take, pass: 1)]
        e.tracks[0].loop = Loop(origin: 0, length: 4, playFrom: 0)      // one bar
        e.tracks[1].notes = [Note(track: 1, note: 48, vel: 100, start: 0, dur: 1, pressed: 0, kind: .take, pass: 1)]
        e.tracks[1].loop = Loop(origin: 0, length: 16, playFrom: 0)     // four bars
        e.start(lead: 0)
        run(e, out, for: 7.7)                                           // just under four bars (the lookahead)
        check(out.played.filter { $0.track == 0 }.count == 4, "the kick every bar")
        check(out.played.filter { $0.track == 1 }.count == 1, "the bass once")
    }),
    ("record quantise snaps a note's start, the loop wraps it", {
        let (e, out) = make()
        e.select(0)
        e.cycleQuant(0); e.cycleQuant(0)                 // 16ths
        e.toggleRecord()
        e.noteOn(0, 60)
        at(out, beat: 1.1); e.noteOn(0, 62)
        at(out, beat: 3.97); e.noteOn(0, 64)
        e.toggleRecord()
        let starts = e.tracks[0].notes.map(\.start).sorted()
        check(near(starts[1], 1) || near(starts[0], 0), "snapped: \(starts)")
        check(starts.contains { near($0, 0) } && starts.contains { near($0, 1) }, "1.1 -> 1, 3.97 -> 4 = 0 round the loop: \(starts)")
    }),
    ("an overdub adds to the loop at its length, and undo takes it off", {
        let (e, out) = make()
        e.select(0)
        e.toggleRecord()
        e.noteOn(0, 60); at(out, beat: 0.5); e.noteOff(0, 60)
        at(out, beat: 3); e.toggleRecord()
        at(out, beat: 4.1); e.tick()
        e.toggleRecord()                                 // overdub
        check(e.rec == .overdub, "overdub")
        at(out, beat: 5); e.noteOn(0, 67); at(out, beat: 5.5); e.noteOff(0, 67)
        at(out, beat: 6); e.toggleRecord()
        check(e.tracks[0].notes.count == 2, "two notes")
        let dub = e.tracks[0].notes.first { $0.note == 67 }
        check(dub.map { near($0.start, 1) } ?? false, "at beat 2 of the bar: \(String(describing: dub?.start))")
        e.undo()
        check(e.tracks[0].notes.count == 1, "undone")
        check(e.canRedo(), "redo there")
        e.redo()
        check(e.tracks[0].notes.count == 2, "redone")
    }),
    ("undo during a take drops it and stays armed", {
        let (e, out) = make()
        e.select(0)
        e.toggleRecord()
        e.noteOn(0, 60); at(out, beat: 1); e.noteOff(0, 60)
        e.undo()
        check(e.rec == .armed, "armed again")
        check(e.tracks[0].notes.isEmpty && e.tracks[0].loop == nil, "nothing left")
    }),
    ("undo of the only take empties the track and its length", {
        let (e, out) = make()
        e.select(0)
        e.toggleRecord()
        e.noteOn(0, 60); at(out, beat: 1); e.noteOff(0, 60)
        at(out, beat: 2); e.toggleRecord()
        at(out, beat: 4.1); e.tick()
        e.undo()
        check(e.tracks[0].loop == nil, "no loop")
        e.redo()
        check(e.tracks[0].loop?.length == 4, "the loop back")
    }),
    ("trim cuts blank bars off the end", {
        let (e, _) = make()
        e.tracks[0].notes = [Note(track: 0, note: 60, vel: 100, start: 1, dur: 1, pressed: 0, kind: .take, pass: 1)]
        e.tracks[0].loop = Loop(origin: 0, length: 12, playFrom: 0)
        check(e.trimLength(0) == 4, "to one bar: \(e.trimLength(0))")
        e.trimTrack(0)
        check(e.tracks[0].loop?.length == 4, "trimmed")
    }),
    ("swing moves the second 16th of each 8th", {
        let (e, _) = make()
        check(near(e.swung(0.25), 0.25), "straight at 50%")
        e.setSwing(66)
        check(near(e.swung(0.25), 0.33), "66%: \(e.swung(0.25))")
        check(near(e.swung(0.5), 0.5), "8ths stay put")
        check(near(e.swung(0), 0), "downbeat stays")
    }),
    ("a stop keeps the take, a start plays from the top", {
        let (e, out) = make()
        e.select(0)
        e.toggleRecord()
        e.noteOn(0, 60); at(out, beat: 1); e.noteOff(0, 60)
        at(out, beat: 5); e.stop()
        check(e.tracks[0].loop?.length == 8, "closed at bar 2's end: \(String(describing: e.tracks[0].loop?.length))")
        check(!e.playing && e.rec == .idle, "stopped")
        check(out.cancels > 0, "scheduled sounds cancelled")
    }),
    ("a groove becomes the loop and its fill plays in place of the end", {
        let (e, out) = make()
        e.loadGroove(0, name: "Test", notes: [(0, 36, 100), (2, 38, 100)], fill: [(0, 45, 100), (2, 47, 100), (3, 49, 100), (4, 36, 100)], bars: 1)
        check(e.tracks[0].loop?.length == 4 && e.tracks[0].groove == "Test", "a one-bar loop")
        e.start(lead: 0)
        run(e, out, for: 0.2)
        check(e.fill(), "fill armed")
        check(e.fillState() == "armed", "armed state")
        run(e, out, for: 4)
        let notes = out.played.map(\.note)
        check(notes.contains(47) && notes.contains(49), "the fill's hits played: \(notes)")
    }),
    ("the click: a beat each, the bar's first accented", {
        let (e, out) = make()
        e.start(lead: 0)
        run(e, out, for: 2.05)
        check(out.clicks.count >= 4, "four beats: \(out.clicks.count)")
        check(out.clicks.first?.1 == true && out.clicks.dropFirst().first?.1 == false, "accent on 1")
    }),
    ("transpose moves notes, refused off the keyboard", {
        let (e, _) = make()
        e.tracks[0].notes = [Note(track: 0, note: 120, vel: 100, start: 0, dur: 1, pressed: 0, kind: .take, pass: 1)]
        check(!e.transpose(0, 12), "refused above 127")
        check(e.transpose(0, -12) && e.tracks[0].notes[0].note == 108, "moved down")
    }),
    ("kit pads: GM notes, folded", {
        check(kitPad(36) == 0 && kitPad(38) == 1, "kick, snare")
        check(kitPad(48) == 0, "C2 folds onto the kick")
        check(KIT[kitPad(42)].name == "Closed HH", "closed hat")
    }),
    ("note names from file names", {
        check(noteFromName("Piano_A#3.wav") == 58, "A#3")
        check(noteFromName("moog-Bb2") == 46, "Bb2")
        check(noteFromName("C4 soft.aif") == 60, "C4")
        check(noteFromName("kick.wav") == nil, "none")
    }),
    ("drum labels abbreviate", {
        check(abbreviate("Low Tom Muted") == "LT Mut", abbreviate("Low Tom Muted"))
        check(abbreviate("Closed HH") == "CH", abbreviate("Closed HH"))
        check(abbreviate("Kick") == "Kick", abbreviate("Kick"))
    }),
]

@main
struct TestMain {
    static func main() {
        let only = CommandLine.arguments.first { $0.hasPrefix("--only=") }.map { String($0.dropFirst(7)) }
        for (name, f) in tests where only.map({ name.hasPrefix($0) }) ?? true {
            let before = failures
            f()
            print("\(failures == before ? "ok  " : "FAIL") \(name)")
        }
        print(failures == 0 ? "\nall passed" : "\n\(failures) check(s) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
