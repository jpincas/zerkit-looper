import AppKit
import Combine
import CoreMIDI
import Foundation
import SwiftUI

/// The pages the pad area shows (the Looper, or a page opened from a side button).
/// What the pad area shows: the looper, the selected track's sound (its own page: an instrument's
/// settings, a kit's grooves, a plugin's board...), the track's FX, or Settings.
enum Page: String { case looper, sound, fx, settings }

/// The app: what main.js was. Owns the sound, the engine and the instruments, and does what every
/// control (on screen, computer keyboard, MIDI keyboards, the Circuit) asks.
final class Looper: ObservableObject {
    static let trackCount = 8

    let registry = Instruments()
    let audio: AudioOut
    let engine: Engine


    @Published var page: Page = .looper
    @Published var jam = false                    // no track selected (the Jam button)
    @Published var notePanel = false {            // the keyboard / kit pads under the panel
        didSet { if notePanel != oldValue { onNotePanel?(notePanel) } }
    }
    /// The window makes room for the playing panel (it grows, rather than the panel shrinking).
    var onNotePanel: ((Bool) -> Void)?
    @Published var shiftLatch = false             // the on-screen Shift: holds for the next press
    @Published var shiftKey = false               // the computer's Shift key
    var circuitShift = false                      // the Circuit's Shift
    @Published var holding: String?               // a Circuit button held for its hold action ("tempo")

    /// Each track's keyboard octave (C<octave> is its lowest key).
    @Published var octaves: [Int]
    /// The instruments the Instrument button cycles through (all the melodic ones to start with).
    @Published var presetOn: [String: Bool] = [:]
    /// Kits, audio and MIDI instruments their buttons cycle through (key -> on; on by default).
    @Published var kitOn: [String: Bool] = [:]
    @Published var audioOn: [String: Bool] = [:]
    @Published var midiOn: [String: Bool] = [:]

    /// Master volume, click level, master filter (0-1).
    @Published var levels = (master: 0.8, click: 0.5, filter: 0.5)

    /// What each input source is holding down, so letting go releases the note it started even if
    /// the octave or track changed in between.
    private(set) var pressed: [String: (track: Int, note: Int)] = [:]

    /// Toasts: a line that fades after a moment.
    @Published var toast: (text: String, warn: Bool, id: Int)?
    private var toastCount = 0

    /// Peaks from the core, for meters (0-1, per track and master).
    private(set) var trackPeaks = [Float](repeating: 0, count: trackCount)

    let defaults: [String]

    // MIDI: the Circuit, keyboards, MIDI instruments (Looper+MIDI.swift).
    var midi: MIDI?
    var circuit: Circuit?
    var boardPadCache: BoardPads?
    var boardAcc: [String: Double] = [:]
    var sustain = false
    var sustained = Set<String>()
    var midiSounding: [String: (dest: MIDIEndpointRef, ch: UInt8, note: Int)] = [:]
    /// Every MIDI message, for the Monitor page.
    var midiMonitor: (([UInt8], String) -> Void)?
    // Audio tracks (Looper+AudioTracks.swift).
    var inputs: [String: AudioInput] = [:]
    var armedFrom: Int64 = -1
    var armedTrack = -1
    var pendingAudio: [() -> Bool] = []
    // Pages (Cards.swift, Editors.swift).
    var cardCache: [String: Cards] = [:]
    @Published var editor: Editor?

    var midiIn: MidiInSettings {
        get { (UserDefaults.standard.data(forKey: "midiIn")).flatMap { try? JSONDecoder().decode(MidiInSettings.self, from: $0) } ?? MidiInSettings() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "midiIn") }
    }

    private var tickTimer: Timer?
    private var frameTimer: Timer?

    init() {
        registry.registerBuiltIns()
        registry.add(InstrumentDef(key: SYNTH_KEY, name: "Synth", kind: .synth, octave: 3))
        audio = AudioOut(trackCount: Self.trackCount, registry: registry)
        engine = Engine(out: audio, trackCount: Self.trackCount)

        // One per track, laid out like the Circuit's track buttons: melodic on 1-4, drums on 5-8.
        let reg = registry
        let firstSampled = reg.all.first { $0.kind == .sampled }?.key ?? SYNTH_KEY
        let have = { (k: String) in reg[k] != nil ? k : firstSampled }
        let kit = reg["kit:Acoustic"] != nil ? "kit:Acoustic" : (reg.all.first { $0.kind == .kit }?.key ?? firstSampled)
        defaults = [have("smp:Grand Piano"), have("smp:Upright Bass"), have("smp:Vibraphone"), have("smp:Cello"), kit, kit, kit, kit]
        octaves = defaults.map { reg[$0]?.octave ?? 4 }
        for d in registry.all where d.kind == .sampled { presetOn[d.key] = true }

        registry.onLoaded = { [weak self] def in
            guard let self else { return }
            for t in 0..<Self.trackCount where self.audio.instruments[t] == def.key { self.audio.sendInstrument(t) }
        }
        for (t, key) in defaults.enumerated() { audio.setInstrument(t, key) }

        loadLevels()
        audio.setClickLevel(levels.click)
        audio.setMasterVolume(levels.master)
        audio.setFilter(levels.filter)
        audio.mix()

        // The scheduler, every 10ms (in every run loop mode, so menus and drags don't stall it).
        let tick = Timer(timeInterval: 0.01, repeats: true) { [weak self] _ in self?.tickEngine() }
        RunLoop.main.add(tick, forMode: .common)
        tickTimer = tick
        let fr = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.displayFrame(seen: HostClock.now) }
        RunLoop.main.add(fr, forMode: .common)
        frameTimer = fr
        startMIDI()
        loadAudioInstruments()
        setUpAudioTracks()
        let dirtyTimer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in self?.refreshProject() }
        RunLoop.main.add(dirtyTimer, forMode: .common)
    }

    private func tickEngine() {
        audio.setTempo(engine.bpm)
        audioTick()
        engine.tick()
    }

    /// A screen frame, from the display link: `seen` is the host time it will be on screen.
    func displayFrame(seen: Double) {
        let audio = self.audio
        Live.shared.seen = seen
        Live.shared.pin = { audio.pinnedNow = audio.audioTime(host: $0) }
        audio.pinnedNow = audio.audioTime(host: seen)
        displayFrame()
        audio.pinnedNow = nil
    }

    /// The display link took over from the timer (in step with the screen).
    func useDisplayLink() { frameTimer?.invalidate(); frameTimer = nil }

    private func displayFrame() {
        audio.poll { e in
            withUnsafeBytes(of: e.track_peak) { raw in
                let p = raw.bindMemory(to: Float.self)
                for t in 0..<Self.trackCount { trackPeaks[t] = max(trackPeaks[t] * 0.9, p[t]) }
            }
        }
        Live.shared.tick()
        // Everything else redraws when the looper's state changes (a take closing on its bar line, a
        // fill ending...), which happens on the clock too, not only on a press.
        let sig = signature()
        if sig != lastSignature { lastSignature = sig; objectWillChange.send() }
    }

    private var lastSignature = ""
    /// What the panel shows that changes on the clock, not on a press: the beat (position, beat
    /// lights), each mini roll's page, held notes growing while recording, the keys sounding.
    private func signature() -> String {
        let e = engine, b = e.beat()
        var s = "\(e.playing)\(e.rec.rawValue)\(e.recTrack)\(e.selected)\(e.bpm)\(e.swing)\(e.click)\(e.canRedo())\(e.fillState() ?? "-")"
        if e.playing { s += "b\(Int((b).rounded(.down)))" }
        if e.rec != .idle && !heldNotes(e.recTrack).isEmpty { s += "h\(Int((b * 8).rounded(.down)))" }
        for (i, t) in e.tracks.enumerated() {
            s += "|\(t.loop?.length ?? 0),\(t.notes.count),\(t.clips.count),\(t.clips.filter { $0.samples != nil }.count),\(t.quant.rawValue)"
            if e.playing, let l = t.loop { s += ",p\(Int((e.trackPos(i, b) / min(l.length, 4 * e.beatsPerBar)).rounded(.down)))" }
        }
        if notePanel { s += "k" + e.loopSounding(e.selected).sorted().map(String.init).joined(separator: ",") + "/" + heldNotes(e.selected).sorted().map(String.init).joined(separator: ",") }
        return s
    }

    // ---- what a track plays -------------------------------------------------------------------

    func inst(_ t: Int) -> InstrumentDef { registry[audio.instruments[t]] ?? registry.all[0] }
    func isDrums(_ t: Int) -> Bool { inst(t).kind == .kit }
    func isAudio(_ t: Int) -> Bool { inst(t).kind == .audio }
    func isMidi(_ t: Int) -> Bool { inst(t).kind == .midi }
    func isSynth(_ t: Int) -> Bool { inst(t).kind == .synth }
    /// What a track button shows: the instrument, or on a synth track its preset.
    func nameOf(_ t: Int) -> String { isSynth(t) ? audio.synth[t].preset : inst(t).name }

    func baseNote(_ t: Int) -> Int { (octaves[t] + 1) * 12 }
    /// What key `s` plays on track t: on instrument and MIDI tracks the s-th semitone of the
    /// two-octave keyboard; on drum tracks kit pad s.
    func noteFor(_ t: Int, _ s: Int) -> Int { isDrums(t) ? KIT[s % KIT.count].note : baseNote(t) + s }
    /// The key (keyboard semitone or kit pad) that shows `note` on track t, or -1.
    func keyFor(_ t: Int, _ note: Int) -> Int {
        if isDrums(t) { return kitPad(note) }
        let s = note - baseNote(t)
        return s >= 0 && s < 24 ? s : -1
    }

    var shiftDown: Bool { shiftLatch || shiftKey || circuitShift }
    /// A press that might be shifted: whether Shift is down, and the on-screen Shift is used up.
    func shifted() -> Bool {
        let s = shiftDown
        shiftLatch = false
        return s
    }

    // ---- playing --------------------------------------------------------------------------------

    func press(_ src: String, _ s: Int, vel: Int = 100) {
        if jam || pressed[src] != nil { return }
        let track = engine.selected
        if isAudio(track) { return }                   // audio tracks record their input, not notes
        let note = noteFor(track, s)
        pressed[src] = (track, note)
        engine.noteOn(track, note, vel)
    }

    /// A note straight from a MIDI keyboard (not a key position).
    func pressNote(_ src: String, _ note: Int, vel: Int) {
        if jam || pressed[src] != nil { return }
        let track = engine.selected
        if isAudio(track) { return }
        pressed[src] = (track, note)
        engine.noteOn(track, note, vel)
    }

    func release(_ src: String) {
        guard let p = pressed[src] else { return }
        pressed[src] = nil
        engine.noteOff(p.track, p.note)
    }

    func releaseAll(prefix: String = "") {
        for src in pressed.keys where prefix.isEmpty || src.hasPrefix(prefix) { release(src) }
    }

    func heldNotes(_ t: Int) -> [Int] { pressed.values.filter { $0.track == t }.map(\.note) }

    // ---- actions (shared by keyboard shortcuts, on-screen controls and the Circuit) --------------

    /// While jamming no track is selected, so what works on the selected track does nothing.
    private var trackActionsBlocked: Bool { jam }

    func play() { engine.playing ? engine.stop() : engine.start() }
    func record() {
        if jam && engine.rec == .idle { return }
        engine.toggleRecord()
    }
    func undo() { engine.undo() }
    func redo() { engine.redo() }
    func clearTrack() { if !trackActionsBlocked { engine.clearTrack(engine.selected) } }
    func trimTrack() { if !trackActionsBlocked { engine.trimTrack(engine.selected) } }
    func clearAll() { engine.clearAll() }
    func toggleClick() { engine.click.toggle() }
    func tempo(_ d: Double) { engine.setTempo(engine.bpm + d) }
    func swing(_ d: Double) { engine.setSwing(engine.swing + d) }

    /// Shift + Octave: move the selected track's notes by an octave (instrument and MIDI tracks).
    func transpose(_ d: Int) {
        if trackActionsBlocked { return }
        let t = engine.selected
        if !isDrums(t) && !isAudio(t) { engine.transpose(t, 12 * d) }
    }
    func octave(_ d: Int) {
        if trackActionsBlocked { return }
        let t = engine.selected
        octaves[t] = max(0, min(7, octaves[t] + d))
    }
    var canTranspose: Bool { !isDrums(engine.selected) && !isAudio(engine.selected) && !engine.tracks[engine.selected].notes.isEmpty }

    /// A track button: that track, back on the Looper from whatever page is open.
    func select(_ t: Int) {
        if page == .settings {
            if t < SettingsModel.pages.count { settingsPage = t; settingsModel.sel = 0; settingsModel.confirmDelete = nil }
            return
        }
        editor = nil
        page = .looper
        jam = false
        engine.select(t)
    }

    /// The Jam button: the first tap goes into Jam; tapped while jamming, it arms the fill.
    func jamButton() {
        if !jam { jam = true; releaseAll(); return }
        engine.fill()
    }

    func setVolume(_ t: Int, _ v: Double) { audio.vol[t] = max(0, min(1, v)); audio.mix(); objectWillChange.send() }
    func setPan(_ t: Int, _ v: Double) { audio.setPan(t, v); objectWillChange.send() }
    func mute(_ t: Int) { audio.mute[t].toggle(); audio.mix(); objectWillChange.send() }
    func solo(_ t: Int) { audio.solo[t].toggle(); audio.mix(); objectWillChange.send() }
    func quant() { if !trackActionsBlocked { engine.cycleQuant(engine.selected) } }

    /// The sounds a button steps through: those of its kind switched on in Settings (the built-in
    /// order for instruments, by name for the rest).
    func soundKeys(_ kind: InstrumentKind) -> [String] {
        let defs = registry.all.filter { $0.kind == kind }
        switch kind {
        case .sampled: return defs.filter { presetOn[$0.key] == true }.map(\.key)
        case .synth: return defs.map(\.key)
        default:
            let on = kind == .kit ? kitOn : kind == .audio ? audioOn : midiOn
            return defs.filter { on[$0.key] != false }.map(\.key).sorted { $0.localizedCompare($1) == .orderedAscending }
        }
    }

    /// A sound button (Instrument, Kits, Plugins, Audio, MIDI): shows the selected track's sound
    /// page, stepping to the next sound of that kind (Shift: the one before). The first press on
    /// a track already playing that kind only shows it.
    func soundButton(_ kind: InstrumentKind, back: Bool = false) {
        if trackActionsBlocked { return }
        editor = nil
        let t = engine.selected, showing = page == .sound
        page = .sound
        if inst(t).kind == kind && !showing { return }
        let keys = soundKeys(kind)
        if keys.isEmpty {
            let what = ["sampled": "instruments", "kit": "kits", "audio": "audio instruments", "midi": "MIDI instruments"]["\(kind)"] ?? "sounds"
            return showToast("No \(what) switched on: see Settings", warn: true)
        }
        let i = keys.firstIndex(of: audio.instruments[t]) ?? (back ? keys.count : -1)
        let key = keys[((i + (back ? -1 : 1)) % keys.count + keys.count) % keys.count]
        if key != audio.instruments[t] { instrument(t, key) }
    }

    /// FX and Settings: a press opens the page, the same again goes back to the Looper.
    func togglePage(_ p: Page) {
        editor = nil
        page = page == p ? .looper : p
    }

    func instrument(_ t: Int, _ key: String) {
        guard let d = registry[key] else { return }
        // Keys held on this track would never get their note-off from the new instrument.
        for (src, p) in pressed where p.track == t { pressed[src] = nil; engine.noteOff(t, p.note) }
        audio.setInstrument(t, key)
        if let o = d.octave { octaves[t] = o }
        if d.kind == .audio { connectAudioInput(t) }
        objectWillChange.send()
    }

    // ---- levels (kept on this Mac) --------------------------------------------------------------

    func setClickLevel(_ v: Double) { levels.click = max(0, min(1, v)); audio.setClickLevel(levels.click); saveLevels() }
    /// The master filter snaps open near the middle. Not remembered: the looper starts unfiltered.
    func setFilter(_ v: Double) {
        let c = max(0, min(1, v))
        levels.filter = abs(c - 0.5) < 0.025 ? 0.5 : c
        audio.setFilter(levels.filter)
    }
    func setMasterVolume(_ v: Double) { levels.master = max(0, min(1, v)); audio.setMasterVolume(levels.master); saveLevels() }

    private func loadLevels() {
        let d = UserDefaults.standard
        if d.object(forKey: "levels.master") != nil { levels.master = d.double(forKey: "levels.master") }
        if d.object(forKey: "levels.click") != nil { levels.click = d.double(forKey: "levels.click") }
    }
    private func saveLevels() {
        UserDefaults.standard.set(levels.master, forKey: "levels.master")
        UserDefaults.standard.set(levels.click, forKey: "levels.click")
    }

    // ---- synth and FX ---------------------------------------------------------------------------

    func setSynth(_ t: Int, _ s: SynthSettings) { audio.setSynth(t, s); objectWillChange.send() }
    func setFx(_ t: Int, _ s: FxSettings) { audio.setFx(t, s); objectWillChange.send() }

    // ---- settings page (filled in later) ---------------------------------------------------------

    @Published var settingsPage = 0
    var settingsModelStore: SettingsModel?
    var settingsPageCount: Int { SettingsModel.pages.count }
    var settingsCanDelete: Bool { settingsModel.canDelete }
    func settingsMove(_ d: Int) { settingsModel.move(d) }
    func settingsEnter() { settingsModel.enter() }
    func settingsDelete() { settingsModel.del() }
    /// The open page's cards on the Circuit's pads (Instruments, Kits, ...), unless an editor is open.
    var cardPage: PadPage? {
        if editor != nil { return nil }
        switch page {
        case .sound: return isDrums(engine.selected) ? grooveCards : nil
        case .settings: return settingsCards
        default: return nil
        }
    }

    // ---- projects (Session.swift) -----------------------------------------------------------------

    @Published var projectName: String?
    @Published var dirty = false
    @Published var circuitConnected = false
    @Published var dialog: Dialog?
    lazy var session = Session(looper: self)
    func save() { session.save() }
    func saveAs() { session.saveAs() }
    func saveTemplate() { session.saveTemplate() }
    func newProject() { session.newProject() }
    func openProject() { session.openList() }
    func refreshProject() {
        if projectName != session.name { projectName = session.name }
        let d = session.isDirty
        if dirty != d { dirty = d }
    }

    // ---- toasts ---------------------------------------------------------------------------------

    func showToast(_ text: String, warn: Bool = false) {
        toastCount += 1
        let id = toastCount
        toast = (text, warn, id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            if self?.toast?.id == id { self?.toast = nil }
        }
    }

    // ---- status ---------------------------------------------------------------------------------

    func status() -> String {
        let bpb = engine.beatsPerBar
        let track = "track \(engine.recTrack + 1)"
        switch engine.rec {
        case .armed: return "Armed · \(track) · starts on your first \(isAudio(engine.recTrack) ? "sound" : "note")"
        case .recording: return "Recording \(track) · bar \(Int(((engine.beat() - engine.recStart) / bpb).rounded(.down)) + 1)"
        case .closing: return "Closing at end of bar \(Int((engine.recEnd - engine.recStart) / bpb))"
        case .overdub: return "Overdub · \(track)"
        case .idle: break
        }
        if let m = engine.master {
            let n = Int(m.length / bpb)
            return "\(engine.playing ? "Looping" : "Loop ready") · \(n) bar\(n > 1 ? "s" : "")"
        }
        return engine.playing ? "Playing" : "Stopped"
    }
}

let SYNTH_KEY = "synth"
let SYNTH_COLOR = PadColor.screen(PadColor.magenta)
