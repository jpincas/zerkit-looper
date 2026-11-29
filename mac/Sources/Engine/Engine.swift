import Foundation

// Transport + open-ended, bar-quantised multi-track looper where every track has its own loop
// length: a 1-bar drum loop simply cycles 8 times under an 8-bar bass. Ported from engine.js.
//
// Every musical position is in beats (quarter notes), never seconds, so tempo changes just
// rescale playback. All tracks run on one clock: a track's position is
// (beat - track.loop.origin) mod track.loop.length, so the alignment you heard while recording
// is kept. Stop + Play restarts from the top of the longest loop.
//
// The engine has no idea what makes the sound: it talks to `out` (AudioOut). Audio tracks hold
// clips instead of notes: one recorded take, a loop long, made by whoever handles onClose.

let LOOKAHEAD = 0.12     // seconds of events scheduled ahead of "now"
let EARLY_GRACE = 0.25   // beats: a first note this close before a bar line starts the take on it
let MIN_DUR = 0.05       // beats: shortest note we store
let HIT = 0.1            // beats: how long a groove's drum hits are
let FILL = 2.0           // beats: a fill plays the end of the groove's loop, this long

/// Record quantise, per track: where a recorded note's start snaps to (in beats).
enum Quant: String, CaseIterable {
    case off, mid, strong
    var grid: Double { switch self { case .off: 0; case .mid: 0.125; case .strong: 0.25 } }
    var next: Quant { let all = Quant.allCases; return all[(all.firstIndex(of: self)! + 1) % all.count] }
}

@inline(__always) func mod(_ a: Double, _ n: Double) -> Double { ((a.truncatingRemainder(dividingBy: n)) + n).truncatingRemainder(dividingBy: n) }

final class Note {
    enum Kind: String { case take, dub, groove }
    let track: Int
    var note: Int
    let vel: Int
    var start: Double
    var dur: Double?          // nil while the key is still down
    var pressed: Double
    let kind: Kind
    let pass: Int
    var notBefore: Double?

    init(track: Int, note: Int, vel: Int, start: Double, dur: Double?, pressed: Double, kind: Kind, pass: Int) {
        self.track = track
        self.note = note
        self.vel = vel
        self.start = start
        self.dur = dur
        self.pressed = pressed
        self.kind = kind
        self.pass = pass
    }
}

/// A recorded take on an audio track: its audio in the core (once there is some), a loop long.
final class Clip {
    let pass: Int
    let seconds: Double
    let id: String
    var samples: OpaquePointer?
    /// Its audio, kept for saving (nil until the take has been cut from the input).
    var left: [Float]?
    var right: [Float]?
    var sampleRate = 48000.0
    /// max(|left|, |right|) per frame, for drawing; nil while there's no audio yet.
    var audioForPeaks: [Float]?
    var peakCache: [Float] = []

    init(pass: Int, seconds: Double, id: String, samples: OpaquePointer? = nil) {
        self.pass = pass
        self.seconds = seconds
        self.id = id
        self.samples = samples
    }
}

struct Loop {
    var origin: Double
    var length: Double
    var playFrom: Double
}

struct FillNote { let note: Int; let vel: Int; let start: Double; let dur: Double }

final class Track {
    var notes: [Note] = []
    var clips: [Clip] = []
    var loop: Loop?
    var quant: Quant = .off
    var fill: [FillNote]?
    var groove: String?
}

enum RecState: String { case idle, armed, recording, closing, overdub }

final class Engine {
    let out: LooperOut
    var bpm = 120.0
    var beatsPerBar = 4.0
    var click = true
    private(set) var playing = false

    // beat = anchorBeat + (time - anchorTime) * bpm / 60
    private var anchorTime = 0.0
    private var anchorBeat = 0.0
    private(set) var scheduledTo = 0.0

    // Record states (one recording at a time, into recTrack):
    //   idle      - nothing recording
    //   armed     - waiting for the first note on recTrack, which fixes where the take starts
    //   recording - open-ended take on an empty track
    //   closing   - Record pressed; still recording until the end of the current bar
    //   overdub   - recording into recTrack's existing loop, at its length
    private(set) var rec: RecState = .idle
    private(set) var recTrack = 0
    private(set) var recStart = 0.0
    private(set) var recEnd = 0.0

    var tracks: [Track]
    private(set) var fillAt: [Int: (from: Double, to: Double)]?
    /// (track, startBeat, endBeat, pass) when a take's length is fixed.
    var onClose: ((Int, Double, Double, Int) -> Void)?
    /// (track, startBeat, endBeat, pass) when an overdub pass ends (kept, not undone).
    var onDubEnd: ((Int, Double, Double, Int) -> Void)?
    private var dubStart = 0.0
    private var fresh = false
    private(set) var selected = 0
    private(set) var swing = 50.0
    private(set) var pass = 0
    private var redoStack: [(pass: Int, tracks: [(i: Int, notes: [Note], clips: [Clip], loop: Loop?)])] = []
    private var held: [String: Note] = [:]

    init(out: LooperOut, trackCount: Int = 2) {
        self.out = out
        tracks = (0..<trackCount).map { _ in Track() }
    }

    // ---- time -----------------------------------------------------------------------------------

    func beat() -> Double { playing ? beatAtTime(out.now()) : anchorBeat }
    func beatAtTime(_ t: Double) -> Double { anchorBeat + (t - anchorTime) * bpm / 60 }
    func timeAt(_ beat: Double) -> Double { anchorTime + (beat - anchorBeat) * 60 / bpm }
    func nextBar(_ beat: Double) -> Double { ((beat / beatsPerBar).rounded(.down) + 1) * beatsPerBar }
    func trackPos(_ t: Int, _ beat: Double) -> Double { let l = tracks[t].loop!; return mod(beat - l.origin, l.length) }

    /// The longest loop: the "song" the transport restarts from, and the display's timeline.
    var master: Loop? {
        var best: Loop?
        for t in tracks { if let l = t.loop, best == nil || l.length > best!.length { best = l } }
        return best
    }
    func isEmpty() -> Bool { tracks.allSatisfy { $0.notes.isEmpty && $0.clips.isEmpty } }
    func hasAudio() -> Bool { tracks.contains { !$0.clips.isEmpty } }

    // ---- transport ------------------------------------------------------------------------------

    func start(lead: Double = 0.05) {
        if playing { return }
        // Restart from the top of the longest loop, keeping every track's alignment to it.
        if let m = master {
            let ref = m.origin
            for t in tracks where t.loop != nil {
                t.loop!.origin = mod(t.loop!.origin - ref, t.loop!.length)
                t.loop!.playFrom = 0
            }
        }
        anchorTime = out.now() + lead
        anchorBeat = 0
        scheduledTo = 0
        fresh = true
        dubStart = 0
        playing = true
    }

    func stop() {
        if !playing { return }
        let b = beat()
        if rec == .recording { closeTake(b) }          // stopping mid-take keeps it
        if rec == .closing { finishTake(min(b, recEnd)) }
        if rec == .overdub { endDub(b) }
        for n in held.values { finalize(n, b) }
        held.removeAll()
        for t in tracks { for n in t.notes { n.notBefore = nil } }   // beats restart from 0
        playing = false
        anchorBeat = 0
        fillAt = nil
        out.cancelScheduled()
    }

    func setSwing(_ pct: Double) { swing = max(50, min(75, pct.rounded())) }

    /// Swing, applied as the loops play: within each 8th note the second 16th moves from halfway
    /// to `swing`% of the way, and everything in between stretches with it.
    func swung(_ b: Double) -> Double {
        if swing == 50 { return b }
        let cell = (b * 2).rounded(.down) / 2, p = b - cell, m = swing / 200
        return cell + (p < 0.25 ? p * (m / 0.25) : m + (p - 0.25) * ((0.5 - m) / 0.25))
    }

    func setTempo(_ value: Double) {
        if hasAudio() { return }                      // recorded audio can't change speed
        let v = max(30, min(300, value.rounded()))
        if playing {
            let now = out.now()
            anchorBeat = beatAtTime(now)
            anchorTime = now
        }
        bpm = v
    }

    /// Move a track's recorded notes by `semis`. Refused if any would leave the MIDI range.
    @discardableResult
    func transpose(_ i: Int, _ semis: Int) -> Bool {
        let notes = tracks[i].notes
        if notes.isEmpty || notes.contains(where: { $0.note + semis < 0 || $0.note + semis > 127 }) { return false }
        for n in notes { n.note += semis }
        return true
    }

    func cycleQuant(_ i: Int) { tracks[i].quant = tracks[i].quant.next }

    /// Snap a recorded start position to the track's grid, wrapping round its loop if it has one.
    func quantise(_ i: Int, _ start: Double) -> Double {
        var s = start
        let g = tracks[i].quant.grid
        if g > 0 { s = (s / g).rounded() * g }
        if let loop = tracks[i].loop { return mod(s, loop.length) }
        return s
    }

    func select(_ track: Int) { if track >= 0 && track < tracks.count { selected = track } }

    // ---- recording ------------------------------------------------------------------------------

    func toggleRecord() {
        switch rec {
        case .idle:
            pass += 1
            redoStack = []
            recTrack = selected
            rec = tracks[recTrack].loop != nil ? .overdub : .armed
            dubStart = beat()
        case .armed: rec = .idle
        case .overdub: endDub(beat())
        case .recording: closeTake(beat())
        case .closing: break                          // already on its way to the bar line
        }
    }

    /// First note while armed: the take starts at the top of the bar it fell in, or at the next
    /// bar line if it was played just ahead of it.
    private func beginTake(_ b: Double) {
        var s = (b / beatsPerBar).rounded(.down) * beatsPerBar
        if s + beatsPerBar - b <= EARLY_GRACE { s += beatsPerBar }
        recStart = s
        rec = .recording
    }

    /// Audio tracks: the first sound while armed starts the take. `at` is the audio-clock time
    /// that sound was played (already corrected for latency).
    func startTake(at: Double) {
        if rec != .armed { return }
        if !playing { start(lead: at - out.now()) }
        beginTake(beatAtTime(at))
    }

    /// Record pressed during the take: this track's length becomes "up to the end of this bar".
    private func closeTake(_ b: Double) {
        recEnd = nextBar(b)
        let t = tracks[recTrack]
        t.loop = Loop(origin: recStart, length: recEnd - recStart, playFrom: recEnd)
        for n in t.notes { n.start = mod(n.start, t.loop!.length) }
        onClose?(recTrack, recStart, recEnd, pass)
        rec = .closing
    }

    private func endDub(_ b: Double) {
        rec = .idle
        if playing && b > dubStart { onDubEnd?(recTrack, dubStart, b, pass) }
    }

    /// A new audio layer (from an overdub) arrives after its pass ended: play it from now on.
    func addClip(_ i: Int, _ clip: Clip) {
        tracks[i].clips.append(clip)
        joinClip(i, clip)
    }

    /// A clip already on the track whose audio has just arrived: play it from now on (the rest of
    /// this pass, and any pass start the scheduler has already gone past).
    func joinClip(_ i: Int, _ clip: Clip) {
        let t = tracks[i]
        guard playing, let loop = t.loop else { return }
        let L = loop.length, spb = 60 / bpm
        let b = beat() + 0.02
        let c0 = loop.origin + ((b - loop.origin) / L).rounded(.down) * L
        out.playClip(i, clip, timeAt(b), (b - c0) * spb)
        var s = c0 + L
        while s < scheduledTo { out.playClip(i, clip, timeAt(s), 0); s += L }
    }

    private func finishTake(_ at: Double) {
        for (key, n) in held where n.kind == .take {
            n.dur = max(MIN_DUR, at - n.pressed)
            held[key] = nil
        }
        rec = .idle
    }

    // ---- clearing & undo --------------------------------------------------------------------------

    func clearAll() {
        for t in tracks { t.notes = []; t.clips = []; t.loop = nil; t.fill = nil; t.groove = nil }
        redoStack = []
        held.removeAll()
        rec = .idle
        resync()
    }

    func clearTrack(_ i: Int) {
        let recordingHere = rec != .idle && recTrack == i
        redoStack = []
        let t = tracks[i]
        t.notes = []; t.clips = []; t.loop = nil; t.fill = nil; t.groove = nil
        dropHeld { $0.track == i }
        if recordingHere { rec = .idle }
        resync()
    }

    /// Trim: cut the track's loop back to the last bar a note starts in. Not on audio tracks.
    func trimLength(_ i: Int) -> Double {
        let t = tracks[i]
        guard let loop = t.loop, t.clips.isEmpty, !t.notes.isEmpty, !(rec != .idle && recTrack == i) else { return 0 }
        let len = ((t.notes.map(\.start).max()! / beatsPerBar).rounded(.down) + 1) * beatsPerBar
        return len < loop.length ? len : 0
    }
    @discardableResult
    func trimTrack(_ i: Int) -> Bool {
        let len = trimLength(i)
        if len == 0 { return false }
        tracks[i].loop!.length = len
        resync()
        return true
    }

    /// Undo: throw away the most recent recording - one take or one overdub pass, on the one track
    /// it was recorded on.
    func undo() {
        if rec == .recording || rec == .closing {
            removePass(pass)
            tracks[recTrack].loop = nil
            pass += 1
            rec = .armed
            resync()
            return
        }
        var last = -1
        if rec == .overdub { last = pass; rec = .idle }
        else { for t in tracks { for n in t.notes { last = max(last, n.pass) }; for c in t.clips { last = max(last, c.pass) } } }
        if last >= 0 { removePass(last, keep: true) }
        resync()
    }

    /// Redo: put back the most recently undone pass. Only when not recording.
    func redo() {
        guard rec == .idle, let entry = redoStack.popLast() else { return }
        for e in entry.tracks {
            let t = tracks[e.i]
            t.notes += e.notes
            t.clips += e.clips
            if t.loop == nil, var l = e.loop { l.playFrom = 0; t.loop = l }
        }
        resync()
    }
    func canRedo() -> Bool { rec == .idle && !redoStack.isEmpty }

    private func removePass(_ p: Int, keep: Bool = false) {
        var saved: [(i: Int, notes: [Note], clips: [Clip], loop: Loop?)] = []
        for (i, t) in tracks.enumerated() {
            let notes = t.notes.filter { $0.pass == p && $0.dur != nil }, clips = t.clips.filter { $0.pass == p }
            if keep && (!notes.isEmpty || !clips.isEmpty) { saved.append((i, notes, clips, t.loop)) }
            t.notes.removeAll { $0.pass == p }
            t.clips.removeAll { $0.pass == p }
            if t.notes.isEmpty && t.clips.isEmpty { t.loop = nil; t.fill = nil; t.groove = nil }
        }
        if !saved.isEmpty { redoStack.append((p, saved)) }
        dropHeld { $0.pass == p }
    }

    private func dropHeld(_ match: (Note) -> Bool) {
        for (key, n) in held where match(n) { held[key] = nil }
    }

    /// Drop everything already handed to the output and schedule again from now.
    func resync() {
        out.cancelScheduled()
        if playing { scheduledTo = beat() }
        fresh = true
    }

    // ---- grooves ----------------------------------------------------------------------------------

    /// Put a groove on a track: its notes become the track's loop, `bars` long, in place of what was
    /// there (one pass, so Undo takes it off again), and its fill is kept for fill().
    @discardableResult
    func loadGroove(_ i: Int, name: String, notes: [(Double, Int, Int)], fill: [(Double, Int, Int)], bars: Int) -> Bool {
        if rec != .idle && recTrack == i { return false }
        let t = tracks[i]
        pass += 1
        let p = pass
        pass += 1                                       // the next recording is a pass of its own
        redoStack = []
        dropHeld { $0.track == i }
        t.notes = notes.map { Note(track: i, note: $0.1, vel: $0.2, start: $0.0, dur: HIT, pressed: 0, kind: .groove, pass: p) }
        t.clips = []
        t.fill = fill.map { FillNote(note: $0.1, vel: $0.2, start: $0.0, dur: HIT) }
        t.groove = name
        t.loop = Loop(origin: 0, length: Double(bars) * beatsPerBar, playFrom: playing ? scheduledTo : 0)
        return true
    }

    /// Fill: arms a fill for the end of the groove's loop. Every track holding one then plays the
    /// last FILL beats of its fill bar in place of its loop's last FILL beats.
    @discardableResult
    func fill() -> Bool {
        if !playing || fillState() != nil { return false }
        let b = beat()
        var at: [Int: (from: Double, to: Double)] = [:]
        for (i, t) in tracks.enumerated() {
            guard let f = t.fill, !f.isEmpty, let loop = t.loop else { continue }
            let L = loop.length
            var to = loop.origin + (((b - loop.origin) / L).rounded(.down) + 1) * L
            if to - FILL < scheduledTo { to += L }
            at[i] = (to - FILL, to)
        }
        if at.isEmpty { return false }
        fillAt = at
        return true
    }
    /// "armed" (waiting for the end of the loop), "playing", or nil.
    func fillState() -> String? {
        guard let fa = fillAt else { return nil }
        let b = beat()
        if fa.values.contains(where: { b >= $0.from && b < $0.to }) { return "playing" }
        return fa.values.contains(where: { b < $0.from }) ? "armed" : nil
    }
    /// While a fill plays: whether one of its hits just sounded.
    func fillHit(within: Double = 0.12) -> Bool {
        guard fillState() == "playing", let fa = fillAt else { return false }
        let b = beat()
        return fa.contains { i, f in
            b >= f.from && b < f.to + within && (tracks[i].fill ?? []).contains { n in
                let abs = f.to - beatsPerBar + n.start
                if abs < f.from { return false }
                let d = b - swung(abs)
                return d >= 0 && d < within
            }
        }
    }

    // ---- notes --------------------------------------------------------------------------------------

    func noteOn(_ track: Int, _ note: Int, _ vel: Int = 100) {
        out.noteOn(track, note, vel)
        let intoRec = track == recTrack
        if rec == .armed && intoRec && !playing { start(lead: 0) }   // the first note starts everything, on beat 1
        if !playing { return }
        let b = beat()
        let key = "\(track):\(note)"
        if let h = held[key] { finalize(h, b); held[key] = nil }
        if !intoRec { return }

        if rec == .armed { beginTake(b) }
        if rec == .closing && b >= recEnd { finishTake(recEnd) }

        var n: Note?
        if rec == .recording || rec == .closing {
            let pressed = max(b, recStart)
            n = Note(track: track, note: note, vel: vel, start: quantise(track, pressed - recStart), dur: nil, pressed: pressed, kind: .take, pass: pass)
        } else if rec == .overdub {
            n = Note(track: track, note: note, vel: vel, start: quantise(track, trackPos(track, b)), dur: nil, pressed: b, kind: .dub, pass: pass)
        }
        if let n {
            // You heard this note live, so if quantise moved it slightly later, don't play it again
            // on this pass: the loop takes over from the next time round.
            n.notBefore = b + Quant.strong.grid
            tracks[track].notes.append(n)
            held[key] = n
        }
    }

    func noteOff(_ track: Int, _ note: Int) {
        out.noteOff(track, note)
        let key = "\(track):\(note)"
        guard let n = held[key] else { return }
        held[key] = nil
        finalize(n, beat())
    }

    private func finalize(_ n: Note, _ b: Double) {
        var end = b
        let takeOpen = rec == .recording && n.track == recTrack
        if n.kind == .take && !takeOpen { end = min(end, recEnd) }
        n.dur = max(MIN_DUR, end - n.pressed)
        if n.kind == .dub, let loop = tracks[n.track].loop { n.dur = min(n.dur!, loop.length) }
    }

    // ---- scheduler (call every ~10-25 ms) -------------------------------------------------------------

    func tick() {
        if !playing { return }
        if rec == .closing && beat() >= recEnd { finishTake(recEnd) }

        let from = scheduledTo
        let to = beatAtTime(out.now() + LOOKAHEAD)
        if to <= from { return }

        if click {
            var k = max(0, from.rounded(.up))
            while k < to {
                out.click(timeAt(k), Int(k) % Int(beatsPerBar) == 0)
                k += 1
            }
        }

        for (ti, t) in tracks.enumerated() {
            guard let loop = t.loop else { continue }
            let origin = loop.origin, L = loop.length, playFrom = loop.playFrom
            let lo = max(from, playFrom)
            for c in t.clips {
                // Scheduling just (re)started: a pass already under way joins part-way through.
                let c0 = origin + ((lo - origin) / L).rounded(.down) * L
                if fresh && c0 < lo && c0 >= playFrom { out.playClip(ti, c, timeAt(lo), (lo - c0) * 60 / bpm) }
                var k = ((lo - origin) / L - 1e-9).rounded(.up)
                var abs = origin + k * L
                while abs < to {
                    if abs >= lo { out.playClip(ti, c, timeAt(abs), 0) }
                    k += 1
                    abs = origin + k * L
                }
            }
            let F: (from: Double, to: Double)? = (t.fill?.isEmpty == false) ? fillAt?[ti] : nil
            for n in t.notes {
                guard let dur = n.dur else { continue }   // still held
                var k = ((lo - origin - n.start) / L - 1e-9).rounded(.up)
                var abs = origin + k * L + n.start
                while abs < to {
                    let inFill = F.map { abs >= $0.from && abs < $0.to } ?? false
                    if abs >= lo && !(n.notBefore.map { abs < $0 } ?? false) && !inFill {
                        out.playNote(ti, n.note, n.vel, timeAt(swung(abs)), timeAt(swung(abs + dur)))
                    }
                    k += 1
                    abs = origin + k * L + n.start
                }
            }
            if let F, let fill = t.fill {
                for n in fill {
                    let abs = F.to - beatsPerBar + n.start
                    if abs >= max(lo, F.from) && abs < to {
                        out.playNote(ti, n.note, n.vel, timeAt(swung(abs)), timeAt(swung(abs + n.dur)))
                    }
                }
            }
        }
        if let fa = fillAt, fa.values.allSatisfy({ from > $0.to + 1 }) { fillAt = nil }
        scheduledTo = to
        fresh = false
    }

    // ---- read-only helpers for the UI ------------------------------------------------------------------

    struct Display { let anchor: Double; let span: Double; let head: Double; let recording: Bool }

    /// The shared timeline every lane is drawn on: where it starts, how long, and the playhead.
    func display() -> Display {
        let bpb = beatsPerBar, b = beat(), m = master
        let mLen = m?.length ?? 0
        if rec == .recording || rec == .closing {
            let rel = b - recStart
            let take = rec == .closing ? recEnd - recStart : max(m != nil ? 0 : 4 * bpb, ((rel / bpb).rounded(.down) + 2) * bpb)
            return Display(anchor: recStart, span: max(mLen, take), head: max(0, rel), recording: true)
        }
        if let m {
            return Display(anchor: m.origin, span: m.length, head: playing ? mod(b - m.origin, m.length) : 0, recording: rec == .overdub)
        }
        return Display(anchor: 0, span: 4 * bpb, head: playing ? mod(max(b, 0), bpb) : 0, recording: rec == .armed)
    }

    struct ViewNote: Equatable { let note: Int; let start: Double; let dur: Double; var ghost = false; var held = false }
    struct ViewClip: Equatable {
        let clip: Clip; let start: Double; let len: Double; let ghost: Bool
        static func == (a: ViewClip, b: ViewClip) -> Bool {
            a.clip === b.clip && a.start == b.start && a.len == b.len && a.ghost == b.ghost && (a.clip.audioForPeaks == nil) == (b.clip.audioForPeaks == nil)
        }
    }
    struct View { let span: Double; let head: Double; let notes: [ViewNote]; let clips: [ViewClip]; let recording: Bool; let length: Double }

    /// A track's notes projected onto the shared timeline. Shorter loops repeat; repeats after the
    /// first pass are marked ghost so they can be drawn fainter.
    func view(_ i: Int) -> View {
        let d = display(), t = tracks[i], b = beat()
        let here = rec != .idle && recTrack == i
        var notes: [ViewNote] = []
        for n in t.notes {
            guard let dur = n.dur else {                 // held right now: from press to playhead
                let x = n.pressed - d.anchor
                if t.loop != nil && rec == .overdub {
                    notes.append(ViewNote(note: n.note, start: mod(n.pressed - d.anchor, d.span), dur: max(0, b - n.pressed), held: true))
                } else if x >= 0 && x < d.span {
                    notes.append(ViewNote(note: n.note, start: x, dur: max(0, b - n.pressed), held: true))
                }
                continue
            }
            guard let loop = t.loop else {               // open take: no repeats yet
                let x = recStart + n.start - d.anchor
                if x >= 0 && x < d.span { notes.append(ViewNote(note: n.note, start: x, dur: dur)) }
                continue
            }
            let L = loop.length
            var k = ((d.anchor - loop.origin - n.start) / L - 1e-9).rounded(.up)
            var x = loop.origin + k * L + n.start - d.anchor
            while x < d.span {
                notes.append(ViewNote(note: n.note, start: x, dur: dur, ghost: x >= L))
                k += 1
                x += L
            }
        }
        var clips: [ViewClip] = []
        if let loop = t.loop {
            let L = loop.length
            for c in t.clips {
                var k = ((d.anchor - loop.origin) / L - 1e-9).rounded(.up) - 1
                var x = loop.origin + k * L - d.anchor
                while x < d.span {
                    if x + L > 0 { clips.append(ViewClip(clip: c, start: x, len: L, ghost: x >= L || x < 0)) }
                    k += 1
                    x += L
                }
            }
        }
        return View(span: d.span, head: d.head, notes: notes, clips: clips, recording: here && d.recording, length: t.loop?.length ?? 0)
    }

    /// A track's loop notes sounding right now (for lighting up keyboards).
    func loopSounding(_ i: Int) -> Set<Int> {
        var s = Set<Int>()
        let t = tracks[i]
        guard let loop = t.loop, playing else { return s }
        let b = beat()
        if b < loop.playFrom { return s }
        let pos = trackPos(i, b)
        for n in t.notes { if let d = n.dur, mod(pos - n.start, loop.length) < d { s.insert(n.note) } }
        return s
    }

    func setPass(_ p: Int) { pass = p }

    /// Restore a saved recording (projects).
    func restore(pass: Int, bpm: Double, swing: Double, click: Bool) {
        self.pass = pass
        self.bpm = bpm
        self.swing = swing
        self.click = click
        redoStack = []
        held.removeAll()
        rec = .idle
    }
}
