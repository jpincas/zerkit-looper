import AVFoundation
import Foundation
import SwiftUI
import ZerkitCore

// The instrument registry (instruments.js). Every sound is keyed by kind:
//   "smp:<name>"    sampled instruments: built-in ones and your own
//   "kit:<name>"    16-pad sample kits
//   "audio:<name>"  audio instruments: an audio input
//   "midi:<name>"   MIDI instruments, played over MIDI
//   "synth"         the synth (plugin #1), each track with its own settings
// `octave` is where the keyboard starts for it.

enum InstrumentKind { case sampled, kit, synth, audio, midi }

/// A pad of the 16-pad kit, in playing order: pads 1-8 are the bottom row (on the Circuit and on
/// screen), 9-16 the row above. Each plays its General MIDI drum note.
struct KitPad { let note: Int; let name: String; let short: String }

let KIT: [KitPad] = [
    KitPad(note: 36, name: "Kick", short: "Kick"), KitPad(note: 38, name: "Snare", short: "Snare"),
    KitPad(note: 39, name: "Clap", short: "Clap"), KitPad(note: 37, name: "Rim", short: "Rim"),
    KitPad(note: 42, name: "Closed HH", short: "CH"), KitPad(note: 44, name: "Pedal HH", short: "Pedal"),
    KitPad(note: 46, name: "Open HH", short: "OH"), KitPad(note: 40, name: "Snare 2", short: "Snr 2"),
    KitPad(note: 41, name: "Tom 1", short: "Tom 1"), KitPad(note: 43, name: "Tom 2", short: "Tom 2"),
    KitPad(note: 45, name: "Tom 3", short: "Tom 3"), KitPad(note: 47, name: "Tom 4", short: "Tom 4"),
    KitPad(note: 49, name: "Crash", short: "Crash"), KitPad(note: 51, name: "Ride", short: "Ride"),
    KitPad(note: 54, name: "Tambourine", short: "Tamb"), KitPad(note: 56, name: "Cowbell", short: "Bell"),
]

/// The kit pad (0-15) a note plays. Notes outside the kit fold onto the GM octave from C1 (36).
func kitPad(_ note: Int) -> Int {
    if let i = KIT.firstIndex(where: { $0.note == note }) { return i }
    let gm = 36 + (((note - 36) % 12) + 12) % 12
    return KIT.firstIndex(where: { $0.note == gm }) ?? 0
}

let NOTE_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
func isBlack(_ semitone: Int) -> Bool { [1, 3, 6, 8, 10].contains(((semitone % 12) + 12) % 12) }
func noteName(_ n: Int) -> String { "\(NOTE_NAMES[n % 12])\(n / 12 - 1)" }

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt32(s, radix: 16) ?? 0xFFFFFF
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// A name's colour from a palette (stable across runs: the browser's string hash).
func colorFor(_ name: String, _ palette: [String], seed: UInt32) -> String {
    var h = seed
    for u in name.unicodeScalars { h = h &* 31 &+ UInt32(truncatingIfNeeded: u.value) }
    return palette[Int(h % UInt32(palette.count))]
}

final class InstrumentDef {
    let key: String
    var name: String
    var color: String
    var octave: Int?
    let kind: InstrumentKind
    var builtIn = false

    // Sampled instruments: zones from files; kits: a file per pad.
    struct ZoneFile { let url: URL; let root: Int, lo: Int, hi: Int, velLo: Int, velHi: Int }
    var release: Double = 0.5
    var zoneFiles: [ZoneFile] = []
    var padFiles: [(url: URL, label: String)?] = []
    var padNames: [String] = []
    var padShort: [String] = []

    /// The audio, once loaded (the core plays it). nil while loading or for kinds without samples.
    var samples: OpaquePointer?
    var loading = false

    // Audio instruments: the input's name. MIDI instruments: the output, channel and own keyboard.
    var input: String?
    var output: String?
    var channel = 1

    init(key: String, name: String, color: String, kind: InstrumentKind, octave: Int? = nil) {
        self.key = key
        self.name = name
        self.color = color
        self.kind = kind
        self.octave = octave
    }

    var swiftColor: Color { Color(hex: color) }
    var isDrums: Bool { kind == .kit }
}

/// All the instruments there are, in the order they were added (menus and cycling keep it).
final class Instruments {
    private(set) var order: [String] = []
    private var defs: [String: InstrumentDef] = [:]
    /// Called on the main thread when an instrument's samples have loaded (the tracks using it
    /// then hand them to the core).
    var onLoaded: ((InstrumentDef) -> Void)?

    subscript(key: String) -> InstrumentDef? { defs[key] }
    var all: [InstrumentDef] { order.compactMap { defs[$0] } }

    func add(_ def: InstrumentDef) {
        if defs[def.key] == nil { order.append(def.key) }
        defs[def.key] = def
    }

    func remove(_ key: String) {
        defs[key] = nil
        order.removeAll { $0 == key }
    }

    // ---- built-in sounds ----------------------------------------------------------------------

    static let samplerColors = ["#e8c26a", "#d0805a", "#7fc4e0", "#c7b7f0", "#9ad06a", "#f08ad0"]
    static let kitColors = ["#e8795a", "#5ab8e8", "#d9b84a", "#9a7ef0", "#5fd39a", "#e86fb0", "#7fd0d6", "#c7d46a"]

    /// The built-in kits and sampled instruments, from the app's Resources (the same folders the
    /// browser version ships). Their audio loads later (load(_:)).
    func registerBuiltIns() {
        guard let res = Bundle.main.resourceURL else { return }
        let kitsDir = res.appendingPathComponent("kits"), instDir = res.appendingPathComponent("instruments")
        for name in Self.names(in: kitsDir) {
            if let def = Self.readKit(kitsDir.appendingPathComponent("\(name).zkit"), fallbackName: name) {
                def.builtIn = true
                add(def)
            }
        }
        for name in Self.names(in: instDir) {
            if let def = Self.readInstrument(instDir.appendingPathComponent("\(name).zinst")) {
                def.builtIn = true
                add(def)
            }
        }
    }

    private static func names(in dir: URL) -> [String] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("index.json")),
              let list = try? JSONSerialization.jsonObject(with: data) as? [String] else { return [] }
        return list
    }

    /// A kit folder: kit.json + samples/.
    static func readKit(_ dir: URL, fallbackName: String) -> InstrumentDef? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("kit.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["format"] as? String == "zerkit-kit" else { return nil }
        let name = json["name"] as? String ?? fallbackName
        let def = InstrumentDef(key: "kit:\(name)", name: name, color: colorFor(name, kitColors, seed: 7), kind: .kit)
        let pads = json["pads"] as? [Any] ?? []
        def.padFiles = (0..<KIT.count).map { i in
            guard i < pads.count, let p = pads[i] as? [String: Any], let file = p["file"] as? String else { return nil }
            return (dir.appendingPathComponent("samples").appendingPathComponent(file), p["label"] as? String ?? file)
        }
        def.padNames = def.padFiles.map { $0?.label ?? "" }
        def.padShort = def.padFiles.map { $0.map { abbreviate($0.label) } ?? "" }
        return def
    }

    /// A sampled instrument folder: instrument.json + samples/.
    static func readInstrument(_ dir: URL) -> InstrumentDef? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("instrument.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["format"] as? String == "zerkit-instrument", let name = json["name"] as? String else { return nil }
        let def = InstrumentDef(key: "smp:\(name)", name: name, color: json["color"] as? String ?? colorFor(name, samplerColors, seed: 11),
                                kind: .sampled, octave: json["octave"] as? Int ?? 4)
        def.release = json["release"] as? Double ?? 0.5
        for z in json["zones"] as? [[String: Any]] ?? [] {
            guard let file = z["file"] as? String else { continue }
            def.zoneFiles.append(.init(url: dir.appendingPathComponent("samples").appendingPathComponent(file),
                                       root: z["root"] as? Int ?? 60, lo: z["lo"] as? Int ?? 0, hi: z["hi"] as? Int ?? 127,
                                       velLo: z["velLo"] as? Int ?? 0, velHi: z["velHi"] as? Int ?? 127))
        }
        return def
    }

    // ---- loading audio ------------------------------------------------------------------------

    private let loadQueue = DispatchQueue(label: "samples", qos: .userInitiated, attributes: .concurrent)

    /// Load an instrument's or kit's audio in the background (once).
    func load(_ key: String) {
        guard let def = defs[key], def.samples == nil, !def.loading, def.kind == .sampled || def.kind == .kit else { return }
        def.loading = true
        let zones: [(URL, Int, Int, Int, Int, Int)]
        if def.kind == .kit {
            zones = def.padFiles.enumerated().compactMap { i, p in p.map { ($0.url, KIT[i].note, KIT[i].note, KIT[i].note, 0, 127) } }
        } else {
            zones = def.zoneFiles.map { ($0.url, $0.root, $0.lo, $0.hi, $0.velLo, $0.velHi) }
        }
        loadQueue.async { [weak self] in
            let started = Date()
            guard let set = zk_samples_create(Int32(zones.count)) else { return }
            let lock = NSLock()
            var ok = 0
            DispatchQueue.concurrentPerform(iterations: zones.count) { i in
                let z = zones[i]
                guard let audio = AudioFileReader.read(z.0) else { return }
                audio.withPointers { l, r, frames in
                    if zk_samples_set_zone(set, Int32(i), l, r, Int64(frames), audio.sampleRate, Int32(z.1), Int32(z.2), Int32(z.3), Int32(z.4), Int32(z.5)) {
                        lock.lock(); ok += 1; lock.unlock()
                    }
                }
            }
            Log.info("loaded \(key): \(ok)/\(zones.count) samples in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            DispatchQueue.main.async {
                def.samples = set
                def.loading = false
                self?.onLoaded?(def)
            }
        }
    }
}

/// Short names for the piano roll's labels: "Low Tom Muted" -> "LT Mut", "Closed HH" -> "CH".
func abbreviate(_ label: String) -> String {
    let abbr: [String: String] = [
        "kick": "K", "snare": "Sn", "clap": "Clp", "rim": "Rim", "rimshot": "Rim", "sidestick": "XS", "cross": "X", "stick": "S",
        "closed": "C", "open": "O", "pedal": "P", "foot": "F", "hh": "H", "hat": "H", "hihat": "HH", "tom": "T", "floor": "F",
        "low": "L", "high": "H", "mid": "M", "crash": "Cr", "ride": "Rd", "bell": "Bl", "flat": "Fl", "splash": "Spl", "china": "Chn",
        "tambourine": "Tamb", "cowbell": "Cowb", "shaker": "Shk", "muted": "Mut", "edge": "Edg", "brush": "Br", "stir": "Stir",
        "dig": "Dig", "conga": "Cga", "tumba": "Tmb", "bongo": "Bgo", "timbale": "Timb", "woodblock": "WBlk", "claves": "Clv",
        "agogo": "Agg", "guiro": "Gro", "cabasa": "Cab", "triangle": "Tri", "darbuka": "Darb", "cajon": "Caj", "snap": "Snp",
        "noise": "Nz", "ghost": "Gh", "crunch": "Crn", "reverse": "Rev", "rumble": "Rmbl", "drop": "Drp",
    ]
    let words = label.split(whereSeparator: { $0 == " " || $0 == "_" || $0 == "-" }).map(String.init)
    let parts = words.map { w -> String in
        if let a = abbr[w.lowercased()] { return a }
        if w.allSatisfy(\.isNumber) { return w }
        return String(w.prefix(4))
    }
    var out = ""
    for (i, p) in parts.enumerated() {
        let glue = i > 0 && p.count == 1 && parts[i - 1].count == 1
        let num = i > 0 && (p.first?.isNumber ?? false) && parts[i - 1].count <= 2
        out += i == 0 || glue || num ? p : " \(p)"
    }
    return out.count > 1 ? String(out.prefix(8)) : String(label.prefix(4))
}

/// Decodes an audio file (WAV, AIFF, FLAC, MP3, M4A...) to float channels at its own rate.
struct AudioFileReader {
    let left: [Float]
    let right: [Float]?
    let sampleRate: Double

    func withPointers(_ body: (UnsafePointer<Float>, UnsafePointer<Float>?, Int) -> Void) {
        left.withUnsafeBufferPointer { l in
            if let right {
                right.withUnsafeBufferPointer { r in body(l.baseAddress!, r.baseAddress!, left.count) }
            } else {
                body(l.baseAddress!, nil, left.count)
            }
        }
    }

    static func read(_ url: URL) -> AudioFileReader? {
        do {
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            let frames = AVAudioFrameCount(file.length)
            guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return nil }
            try file.read(into: buf)
            guard let ch = buf.floatChannelData else { return nil }
            let n = Int(buf.frameLength)
            let l = Array(UnsafeBufferPointer(start: ch[0], count: n))
            let r = buf.format.channelCount > 1 ? Array(UnsafeBufferPointer(start: ch[1], count: n)) : nil
            return AudioFileReader(left: l, right: r, sampleRate: file.processingFormat.sampleRate)
        } catch {
            Log.error("can't read \(url.lastPathComponent): \(error)")
            return nil
        }
    }
}
