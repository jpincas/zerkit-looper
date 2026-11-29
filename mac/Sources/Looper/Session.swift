import AppKit
import Foundation
import ZerkitCore

/// A screen over the panel: a name box, or a list to choose from (projects, templates, "save first?").
struct Dialog {
    struct Row {
        var name: String
        var when = ""
        var tracks: [(color: String, on: Bool)] = []
        var tempo = ""
        var current = false
    }
    enum Kind {
        case name(initial: String, note: String, save: (String) -> Void, exists: (String) -> Bool)
        case list(rows: [Row], pick: (Int) -> Void)
    }
    var title: String
    var kind: Kind
    var warn: String?
    var selected = 0
    var hint = ""
}

/// The current project: saving it, opening others, starting a new one (session.js, projects.js,
/// templates.js). A project is a folder in the projects folder, as in the browser:
///   My Song.zerkit/
///     project.json      everything but the audio
///     audio/*.wav       one 32-bit float WAV per recorded take or overdub layer
final class Session {
    static let format = "zerkit-project", ext = ".zerkit"
    unowned let looper: Looper
    private(set) var name: String?
    private var savedKey = ""
    private var lastTemplate: String?

    init(looper: Looper) { self.looper = looper }

    // ---- the projects folder ------------------------------------------------------------------------

    /// ~/Music/Zerkit (Dev: ~/Music/Zerkit Dev), or the one chosen in Settings.
    var folder: URL {
        if let p = UserDefaults.standard.string(forKey: "projectsFolder") { return URL(fileURLWithPath: p) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(Flavor.isDev ? "Music/Zerkit Dev" : "Music/Zerkit")
    }
    func setFolder(_ url: URL) {
        UserDefaults.standard.set(url.path, forKey: "projectsFolder")
        looper.loadUserSounds()
    }
    private func dir(_ n: String) -> URL { folder.appendingPathComponent(n + Self.ext) }
    func exists(_ n: String) -> Bool { FileManager.default.fileExists(atPath: dir(n).appendingPathComponent("project.json").path) }

    /// Recent projects, newest first.
    func list() -> [(name: String, savedAt: Double, json: [String: Any])] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.filter { $0.lastPathComponent.hasSuffix(Self.ext) }.compactMap { d in
            let f = d.appendingPathComponent("project.json")
            guard let data = try? Data(contentsOf: f), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let mod = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
            return (String(d.lastPathComponent.dropLast(Self.ext.count)), (json["savedAt"] as? Double).map { $0 / 1000 } ?? mod, json)
        }.sorted { $0.savedAt > $1.savedAt }
    }

    // ---- the looper's state <-> a project ------------------------------------------------------------

    func snapshot() -> (json: [String: Any], audio: [String: Clip]) {
        let l = looper, e = l.engine, a = l.audio
        var audioFiles: [String: Clip] = [:]
        let tracks: [[String: Any]] = e.tracks.enumerated().map { t, tr in
            let key = a.instruments[t], d = l.registry[key]
            var out: [String: Any] = [
                "instrument": key, "octave": l.octaves[t], "quant": tr.quant.rawValue,
                "volume": a.vol[t], "pan": a.pan[t], "mute": a.mute[t], "solo": a.solo[t],
                "fx": a.fx[t].json, "synth": a.synth[t].json,
                "loop": tr.loop.map { ["origin": $0.origin, "length": $0.length] as Any } ?? NSNull(),
                "notes": tr.notes.compactMap { n -> [String: Any]? in
                    guard let dur = n.dur else { return nil }
                    return ["note": n.note, "vel": n.vel, "start": n.start, "dur": dur, "pass": n.pass, "kind": n.kind.rawValue]
                },
            ]
            if let fill = tr.fill {
                out["fill"] = fill.map { ["note": $0.note, "vel": $0.vel, "start": $0.start, "dur": $0.dur] }
                out["groove"] = tr.groove.map { $0 as Any } ?? NSNull()
            }
            func orNull(_ s: String?) -> Any { s.map { $0 as Any } ?? NSNull() }
            if d?.kind == .midi { out["midi"] = ["output": orNull(d?.output), "channel": d?.channel ?? 1, "input": orNull(d?.input)] }
            if d?.kind == .audio {
                out["input"] = orNull(d?.input)
                out["clips"] = tr.clips.map { c -> [String: Any] in
                    let file = "audio/\(c.id).wav"
                    audioFiles[file] = c
                    return ["file": file, "pass": c.pass, "seconds": c.seconds]
                }
            }
            return out
        }
        let json: [String: Any] = [
            "format": Self.format, "version": 1,
            "tempo": e.bpm, "swing": e.swing, "click": e.click, "beatsPerBar": e.beatsPerBar,
            "nextPass": e.pass,
            "presetsOn": l.presetOn,
            "kitsOff": l.kitOn.filter { !$0.value }.keys.sorted(),
            "audiosOff": l.audioOn.filter { !$0.value }.keys.sorted(),
            "midisOff": l.midiOn.filter { !$0.value }.keys.sorted(),
            "tracks": tracks,
        ]
        return (json, audioFiles)
    }

    private func key(_ json: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
    var isDirty: Bool { key(snapshot().json) != savedKey }
    func markSaved() { savedKey = key(snapshot().json) }

    /// A template: the project without its recordings.
    private func template(_ json: [String: Any]) -> [String: Any] {
        var out = json
        out["nextPass"] = nil
        out["tracks"] = (json["tracks"] as? [[String: Any]] ?? []).map { t in
            var x = t
            for k in ["loop", "notes", "clips", "fill", "groove"] { x[k] = nil }
            return x
        }
        return out
    }

    /// Put a project's state into the looper. `audio` loads a clip's file (nil: none, e.g. a template).
    func restore(_ json: [String: Any], audio loadAudio: ((String) throws -> AudioFileReader)?) throws {
        guard json["format"] as? String == Self.format else { throw err("not a Zerkit project") }
        let l = looper, e = l.engine, a = l.audio
        let tracks = json["tracks"] as? [[String: Any]] ?? []
        // Load the audio first, so a missing file leaves the current project untouched.
        var clips: [[Clip]] = []
        for t in tracks {
            var list: [Clip] = []
            for c in t["clips"] as? [[String: Any]] ?? [] {
                guard let file = c["file"] as? String, let loadAudio else { continue }
                let audio = try loadAudio(file)
                let id = String((file.split(separator: "/").last ?? "").dropLast(4))
                list.append(l.makeClip(pass: c["pass"] as? Int ?? 0, seconds: c["seconds"] as? Double ?? 0, id: id, audio: audio))
            }
            clips.append(list)
        }
        e.stop()
        e.clearAll()
        e.setTempo(json["tempo"] as? Double ?? 120)
        e.setSwing(json["swing"] as? Double ?? 50)
        e.click = json["click"] as? Bool ?? true
        for (k, on) in json["presetsOn"] as? [String: Bool] ?? [:] where l.presetOn[k] != nil { l.presetOn[k] = on }
        let kitsOff = Set(json["kitsOff"] as? [String] ?? []), audiosOff = Set(json["audiosOff"] as? [String] ?? []), midisOff = Set(json["midisOff"] as? [String] ?? [])
        for k in l.kitOn.keys { l.kitOn[k] = !kitsOff.contains(k) }
        for k in l.audioOn.keys { l.audioOn[k] = !audiosOff.contains(k) }
        for k in l.midiOn.keys { l.midiOn[k] = !midisOff.contains(k) }
        let retired = ["keys": "smp:Grand Piano", "organ": "smp:Grand Piano", "bass": "smp:Upright Bass",
                       "pad": "smp:Cello", "pluck": "smp:Harp", "bell": "smp:Vibraphone"]
        var lost = Set<String>()
        for (i, t) in tracks.enumerated() where i < Looper.trackCount {
            var inst = t["instrument"] as? String ?? l.defaults[i]
            if inst == "drums" { inst = l.defaults[4] }
            if let r = retired[inst] { inst = r }
            let input = t["input"] as? String
            if inst == "audio" { inst = l.ensureAudioInstrument(name: input ?? "Audio input", input: input) }
            else if inst.hasPrefix("audio:") && l.registry[inst] == nil { l.ensureAudioInstrument(name: String(inst.dropFirst(6)), input: input) }
            else if inst.hasPrefix("midi:") && l.registry[inst] == nil {
                let m = t["midi"] as? [String: Any] ?? [:]
                l.registerMidiInstrument(name: String(inst.dropFirst(5)), output: m["output"] as? String, channel: m["channel"] as? Int ?? 1, input: m["input"] as? String)
                l.saveMidiInstruments()
            }
            if l.registry[inst] == nil {
                lost.insert(inst.split(separator: ":").dropFirst().joined(separator: ":"))
                inst = inst.hasPrefix("kit:") ? l.defaults[4] : l.defaults[0]
            }
            l.instrument(i, inst)
            l.octaves[i] = t["octave"] as? Int ?? l.octaves[i]
            let tr = e.tracks[i]
            tr.quant = Quant(rawValue: t["quant"] as? String ?? "off") ?? .off
            tr.notes = (t["notes"] as? [[String: Any]] ?? []).map { n in
                Note(track: i, note: n["note"] as? Int ?? 60, vel: n["vel"] as? Int ?? 100, start: n["start"] as? Double ?? 0,
                     dur: n["dur"] as? Double ?? MIN_DUR, pressed: 0, kind: Note.Kind(rawValue: n["kind"] as? String ?? "take") ?? .take,
                     pass: n["pass"] as? Int ?? 0)
            }
            tr.clips = i < clips.count ? clips[i] : []
            if let lp = t["loop"] as? [String: Any], let o = lp["origin"] as? Double, let len = lp["length"] as? Double { tr.loop = Loop(origin: o, length: len, playFrom: 0) }
            else { tr.loop = nil }
            tr.fill = (t["fill"] as? [[String: Any]])?.map { FillNote(note: $0["note"] as? Int ?? 36, vel: $0["vel"] as? Int ?? 100, start: $0["start"] as? Double ?? 0, dur: $0["dur"] as? Double ?? HIT) }
            tr.groove = t["groove"] as? String
            a.vol[i] = t["volume"] as? Double ?? 0.8
            a.mute[i] = t["mute"] as? Bool ?? false
            a.solo[i] = t["solo"] as? Bool ?? false
            a.setPan(i, t["pan"] as? Double ?? 0)
            a.setFx(i, FxSettings.read(t["fx"]))
            a.setSynth(i, SynthSettings.read(t["synth"]))
        }
        a.mix()
        if !lost.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { l.showToast("Not found: \(lost.sorted().joined(separator: ", ")) (using a built-in instead)", warn: true) }
        }
        let passes = tracks.flatMap { ($0["notes"] as? [[String: Any]] ?? []) + ($0["clips"] as? [[String: Any]] ?? []) }.compactMap { $0["pass"] as? Int }
        e.setPass(json["nextPass"] as? Int ?? 1 + (passes.max() ?? 0))
        l.objectWillChange.send()
    }

    /// The stock setup (a new project without a default template).
    func reset() {
        let l = looper, e = l.engine
        e.stop()
        e.clearAll()
        e.setTempo(120)
        e.setSwing(50)
        for k in l.presetOn.keys { l.presetOn[k] = true }
        for k in l.kitOn.keys { l.kitOn[k] = true }
        for k in l.audioOn.keys { l.audioOn[k] = true }
        for k in l.midiOn.keys { l.midiOn[k] = true }
        for (i, inst) in l.defaults.enumerated() {
            l.instrument(i, inst)
            e.tracks[i].quant = .off
            l.audio.vol[i] = 0.8
            l.audio.mute[i] = false
            l.audio.solo[i] = false
            l.audio.setPan(i, 0)
            l.audio.setFx(i, Presets.shared.fxPreset(0))
            l.audio.setSynth(i, Presets.shared.synthPreset(0))
        }
        l.audio.mix()
        e.setPass(0)
    }

    private func err(_ s: String) -> NSError { NSError(domain: "Zerkit", code: 1, userInfo: [NSLocalizedDescriptionKey: s]) }

    // ---- saving and opening ---------------------------------------------------------------------------

    @discardableResult
    func write(_ n: String) -> Bool {
        let (json, audio) = snapshot()
        if audio.values.contains(where: { $0.left == nil }) { looper.showToast("Still recording audio: try again in a moment", warn: true); return false }
        let d = dir(n), audioDir = d.appendingPathComponent("audio"), fm = FileManager.default
        do {
            try fm.createDirectory(at: audioDir, withIntermediateDirectories: true)
            // Recordings never change, so a file that's there is the same audio.
            var keep = Set<String>()
            for (path, clip) in audio {
                let file = String(path.split(separator: "/").last!)
                keep.insert(file)
                let url = audioDir.appendingPathComponent(file)
                if fm.fileExists(atPath: url.path) { continue }
                try WavFile.write32(url, left: clip.left!, right: clip.right, sampleRate: clip.sampleRate)
            }
            for f in (try? fm.contentsOfDirectory(atPath: audioDir.path)) ?? [] where !keep.contains(f) { try? fm.removeItem(at: audioDir.appendingPathComponent(f)) }
            var full = json
            full["savedAt"] = (Date().timeIntervalSince1970 * 1000).rounded()
            full["summary"] = summary(json)
            let data = try JSONSerialization.data(withJSONObject: full, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: d.appendingPathComponent("project.json"), options: .atomic)
            name = n
            savedKey = key(json)
            UserDefaults.standard.set(n, forKey: "lastProject")
            looper.showToast("Saved · \(n)")
            looper.refreshProject()
            return true
        } catch {
            looper.showToast("Couldn't save: \(error.localizedDescription)", warn: true)
            return false
        }
    }

    /// For the Open list: tempo, and each track's colour and loop length in bars.
    private func summary(_ json: [String: Any]) -> [String: Any] {
        let bpb = json["beatsPerBar"] as? Double ?? 4
        return ["tempo": json["tempo"] ?? 120, "tracks": (json["tracks"] as? [[String: Any]] ?? []).map { t -> [String: Any] in
            let len = (t["loop"] as? [String: Any])?["length"] as? Double ?? 0
            return ["color": looper.registry[t["instrument"] as? String ?? ""]?.color ?? "#888888", "bars": len / bpb]
        }]
    }

    @discardableResult
    func open(_ n: String) -> Bool {
        let d = dir(n)
        do {
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: d.appendingPathComponent("project.json"))) as? [String: Any] ?? [:]
            looper.loadUserSounds()
            try restore(json) { file in
                guard let a = AudioFileReader.read(d.appendingPathComponent(file)) else { throw self.err("can't read \(file)") }
                return a
            }
            name = n
            markSaved()
            UserDefaults.standard.set(n, forKey: "lastProject")
            looper.dialog = nil
            looper.showToast("Opened · \(n)")
            looper.refreshProject()
            return true
        } catch {
            looper.showToast("Couldn't open “\(n)”: \(error.localizedDescription)", warn: true)
            return false
        }
    }

    /// At launch: the last project, as last saved; or the default template.
    func startup() {
        if let last = UserDefaults.standard.string(forKey: "lastProject"), exists(last), open(last) { return }
        if let d = Templates.defaultName { fromTemplate(d, quiet: true) } else { markSaved() }
    }

    // ---- the screens ------------------------------------------------------------------------------------

    static func stamp(_ d: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f.string(from: d)
    }

    static func ago(_ t: Double) -> String {
        let s = Date().timeIntervalSince1970 - t
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        if s < 86400 { return "\(Int(s / 3600)) h ago" }
        if s < 86400 * 7 { return "\(Int(s / 86400)) d ago" }
        return DateFormatter.localizedString(from: Date(timeIntervalSince1970: t), dateStyle: .short, timeStyle: .none)
    }

    private func nameBox(_ title: String, _ initial: String, note: String? = nil, exists: ((String) -> Bool)? = nil, save: ((String) -> Void)? = nil, after: (() -> Void)? = nil) {
        let ex = exists ?? { [weak self] n in n != self?.name && (self?.exists(n) ?? false) }
        let sv = save ?? { [weak self] n in if self?.write(n) == true { after?() } }
        looper.dialog = Dialog(title: title, kind: .name(initial: initial, note: note ?? "In \(folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))", save: sv, exists: ex))
    }

    func save() { if let name { write(name) } else { nameBox("Save project", Self.stamp()) } }
    func saveAs() { nameBox("Save as", name.map { "\($0) copy" } ?? Self.stamp()) }

    func openList() {
        if looper.dialog != nil { looper.dialog = nil; return }
        let items = list()
        let dirty = isDirty && !looper.engine.isEmpty()
        let rows = items.map { p -> Dialog.Row in
            let s = p.json["summary"] as? [String: Any]
            let tracks = (s?["tracks"] as? [[String: Any]] ?? []).map { ($0["color"] as? String ?? "#888888", ($0["bars"] as? Double ?? 0) > 0) }
            return Dialog.Row(name: p.name, when: p.name == name ? "open now" : Self.ago(p.savedAt), tracks: tracks,
                              tempo: "\(Int((s?["tempo"] as? Double) ?? 120)) BPM", current: p.name == name)
        }
        looper.dialog = Dialog(title: "Open", kind: .list(rows: rows, pick: { [weak self] i in self?.open(items[i].name) }),
                               warn: items.isEmpty ? "No projects yet" : dirty ? "\(name.map { "“\($0)” has" } ?? "This project has") unsaved changes. Opening another discards them." : nil)
    }

    /// Unsaved changes: Save current (chosen to start with) or Continue without saving, then `next`.
    private func saveFirst(_ next: @escaping () -> Void) {
        let rows = [Dialog.Row(name: "Save current"), Dialog.Row(name: "Continue without saving")]
        looper.dialog = Dialog(title: "\(name.map { "“\($0)”" } ?? "This project") has unsaved changes", kind: .list(rows: rows, pick: { [weak self] i in
            guard let self else { return }
            self.looper.dialog = nil
            if i == 1 { return next() }
            if let n = self.name { if self.write(n) { next() } } else { self.nameBox("Save project", Self.stamp(), after: next) }
        }))
    }

    /// New project: save first if there are unsaved changes, then pick what to start from.
    func newProject() {
        if looper.dialog != nil { looper.dialog = nil; return }
        if isDirty && !looper.engine.isEmpty() { saveFirst { [weak self] in self?.templateList() } } else { templateList() }
    }

    private func templateList() {
        let list = Templates.list, dflt = Templates.defaultName
        var rows = [Dialog.Row(name: "Stock setup", when: dflt == nil ? "★ default" : "built in", tracks: looper.defaults.map { (looper.registry[$0]?.color ?? "#888888", true) }, tempo: "120 BPM", current: dflt == nil)]
        rows += list.map { t in
            let tracks = (t.json["tracks"] as? [[String: Any]] ?? []).map { (looper.registry[$0["instrument"] as? String ?? ""]?.color ?? "#888888", true) }
            return Dialog.Row(name: t.name, when: t.name == dflt ? "★ default" : Self.ago(t.savedAt), tracks: tracks, tempo: "\(Int(t.json["tempo"] as? Double ?? 120)) BPM", current: t.name == dflt)
        }
        let names: [String?] = [nil] + list.map(\.name)
        looper.dialog = Dialog(title: "New project", kind: .list(rows: rows, pick: { [weak self] i in self?.fromTemplate(names[i]) }),
                               selected: max(0, names.firstIndex(of: dflt) ?? 0))
    }

    /// A new, unnamed project with a template's setup (nil: the stock setup).
    func fromTemplate(_ tname: String?, quiet: Bool = false) {
        let t = tname.flatMap { Templates.get($0) }
        do {
            if let t { looper.loadUserSounds(); try restore(t.json, audio: nil) } else { reset() }
        } catch {
            looper.showToast("Couldn't use the template “\(tname ?? "")”: \(error.localizedDescription)", warn: true)
            reset()
        }
        looper.engine.setPass(0)
        name = nil
        markSaved()
        looper.dialog = nil
        if !quiet {
            UserDefaults.standard.removeObject(forKey: "lastProject")
            looper.showToast(t.map { "New project · \($0.name)" } ?? "New project")
        }
        looper.refreshProject()
    }

    /// Save template: the setup under a name of your choice.
    func saveTemplate() {
        nameBox("Save template", lastTemplate ?? "My setup", note: "Everything but the recordings", exists: { Templates.get($0) != nil }, save: { [weak self] n in
            guard let self else { return }
            Templates.save(n, self.template(self.snapshot().json))
            self.lastTemplate = n
            self.looper.showToast("Template saved · \(n)")
        })
    }
}

/// Templates: a project's setup without its recordings, kept on this Mac (the browser kept them
/// in localStorage). One can be the default, used for every new project and at launch.
enum Templates {
    struct T { let name: String; let savedAt: Double; let json: [String: Any] }

    static var list: [T] {
        guard let data = UserDefaults.standard.data(forKey: "templates"),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap { d in
            guard let n = d["name"] as? String, let j = d["json"] as? [String: Any] else { return nil }
            return T(name: n, savedAt: (d["savedAt"] as? Double ?? 0) / 1000, json: j)
        }.sorted { $0.savedAt > $1.savedAt }
    }
    static func get(_ name: String) -> T? { list.first { $0.name == name } }
    private static func store(_ l: [T]) {
        let arr = l.map { ["name": $0.name, "savedAt": $0.savedAt * 1000, "json": $0.json] as [String: Any] }
        if let data = try? JSONSerialization.data(withJSONObject: arr) { UserDefaults.standard.set(data, forKey: "templates") }
    }
    static func save(_ name: String, _ json: [String: Any]) {
        store(list.filter { $0.name != name } + [T(name: name, savedAt: Date().timeIntervalSince1970, json: json)])
    }
    static func remove(_ name: String) {
        if defaultName == name { setDefault(nil) }
        store(list.filter { $0.name != name })
    }
    static var defaultName: String? {
        guard let n = UserDefaults.standard.string(forKey: "defaultTemplate"), get(n) != nil else { return nil }
        return n
    }
    static func setDefault(_ name: String?) { UserDefaults.standard.set(name, forKey: "defaultTemplate") }
}

/// 32-bit float WAV, as the browser saved its recordings (lossless).
enum WavFile {
    static func write32(_ url: URL, left: [Float], right: [Float]?, sampleRate: Double) throws {
        let ch = right == nil ? 1 : 2, n = left.count, bytes = 44 + n * ch * 4
        var d = Data(capacity: bytes)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(bytes - 8)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(3); u16(UInt16(ch)); u32(UInt32(sampleRate)); u32(UInt32(sampleRate) * UInt32(ch * 4))
        u16(UInt16(ch * 4)); u16(32)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(n * ch * 4))
        var inter = [Float](repeating: 0, count: n * ch)
        for i in 0..<n { inter[i * ch] = left[i]; if let right { inter[i * ch + 1] = right[i] } }
        inter.withUnsafeBufferPointer { d.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: UInt8.self), count: n * ch * 4)) }
        try d.write(to: url, options: .atomic)
    }
}
