import SwiftUI
import ZerkitCore

/// "Piano_A#3.wav", "moog-Bb2", "C4 soft" -> MIDI note, or nil.
func noteFromName(_ file: String) -> Int? {
    let base = (file as NSString).deletingPathExtension
    guard let re = try? NSRegularExpression(pattern: #"(?:^|[^A-Za-z])([A-Ga-g])([#sb]?)(-?\d)(?!\d)"#),
          let m = re.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)),
          let l = Range(m.range(at: 1), in: base), let a = Range(m.range(at: 2), in: base), let o = Range(m.range(at: 3), in: base) else { return nil }
    let n = ["c": 0, "d": 2, "e": 4, "f": 5, "g": 7, "a": 9, "b": 11][base[l].lowercased()]! + (["#": 1, "s": 1, "b": -1][String(base[a])] ?? 0)
    return 12 * (Int(base[o])! + 1) + n
}

/// The instrument maker (instpage.js): sampled instruments from a MIDI instrument played note by note
/// and recorded through an audio instrument's input, or from dropped files (each one's note from its
/// name). Made with the Circuit in mind: knobs 1-8 are the eight settings, Play starts or stops
/// sampling, Record saves.
final class InstrumentDraft: ObservableObject {
    struct Zone { var root: Int; var layer: Int; var left: [Float]; var right: [Float]?; var sampleRate: Double }
    struct Setting { let name: String; let min: Double; let max: Double; let step: Double; let list: [Double]?; let fmt: (Double) -> String }

    static let settings: [Setting] = [
        .init(name: "Low note", min: 21, max: 96, step: 1, list: nil, fmt: { noteName(Int($0)) }),
        .init(name: "High note", min: 36, max: 108, step: 1, list: nil, fmt: { noteName(Int($0)) }),
        .init(name: "Every", min: 0, max: 0, step: 0, list: [1, 2, 3, 4, 6, 12], fmt: { "\(Int($0)) st" }),
        .init(name: "Layers", min: 0, max: 0, step: 0, list: [1, 2, 3], fmt: { "\(Int($0)) vel" }),
        .init(name: "Note length", min: 0.3, max: 8, step: 0.1, list: nil, fmt: { String(format: "%.1fs", $0) }),
        .init(name: "Tail", min: 0.1, max: 6, step: 0.1, list: nil, fmt: { String(format: "%.1fs", $0) }),
        .init(name: "Release", min: 0.05, max: 3, step: 0.05, list: nil, fmt: { String(format: "%.2fs", $0) }),
        .init(name: "Octave", min: 1, max: 6, step: 1, list: nil, fmt: { "C\(Int($0))" }),
    ]
    static let vels: [Int: [Int]] = [1: [100], 2: [64, 120], 3: [45, 85, 125]]

    unowned let looper: Looper
    @Published var name: String
    let from: String?
    @Published var zones: [Zone] = []
    @Published var values: [Double] = [36, 84, 3, 1, 2, 1, 0.4, 3]
    @Published var midiKey: String
    @Published var audioKey: String
    @Published var status: String?            // sampling: what it's doing
    private var stopped = false
    private var acc = [Double](repeating: 0, count: 8)

    init(looper: Looper, key: String?) {
        self.looper = looper
        let d = key.flatMap { looper.registry[$0] }
        name = d?.name ?? ""
        from = d?.name
        midiKey = looper.registry.all.first { $0.kind == .midi }?.key ?? ""
        audioKey = looper.registry.all.first { $0.kind == .audio }?.key ?? ""
        if let d {
            values[6] = d.release
            values[7] = Double(d.octave ?? 3)
            let layerStarts = Array(Set(d.zoneFiles.map(\.velLo))).sorted()
            for z in d.zoneFiles {
                guard let a = AudioFileReader.read(z.url) else { continue }
                zones.append(Zone(root: z.root, layer: layerStarts.firstIndex(of: z.velLo) ?? 0, left: a.left, right: a.right, sampleRate: a.sampleRate))
            }
            values[3] = Double(min(3, max(1, layerStarts.count)))
        }
    }

    // Knob turns (screen or Circuit). Listed settings step every few clicks.
    func nudge(_ k: Int, _ delta: Double) {
        let p = Self.settings[k]
        if let list = p.list {
            acc[k] += delta
            if abs(acc[k]) < 3 { return }
            let i = max(0, min(list.count - 1, (list.firstIndex(of: values[k]) ?? 0) + (acc[k] > 0 ? 1 : -1)))
            acc[k] = 0
            values[k] = list[i]
        } else {
            values[k] = max(p.min, min(p.max, ((values[k] + delta * p.step) / p.step).rounded() * p.step))
        }
        if values[1] < values[0] + 1 { values[1] = values[0] + 1 }
    }
    func fraction(_ k: Int) -> Double {
        let p = Self.settings[k]
        if let list = p.list { return Double(list.firstIndex(of: values[k]) ?? 0) / Double(list.count - 1) }
        return (values[k] - p.min) / (p.max - p.min)
    }
    func setFraction(_ k: Int, _ f: Double) {
        let p = Self.settings[k], c = max(0, min(1, f))
        if let list = p.list { values[k] = list[Int((c * Double(list.count - 1)).rounded())] }
        else { values[k] = ((p.min + c * (p.max - p.min)) / p.step).rounded() * p.step }
        if values[1] < values[0] + 1 { values[1] = values[0] + 1 }
    }
    func label(_ k: Int) -> String { Self.settings[k].fmt(values[k]) }

    var plan: [Int] { stride(from: Int(values[0]), through: Int(values[1]), by: Int(values[2])).map { $0 } }
    var summary: String {
        let n = plan.count, layers = Int(values[3]), secs = Double(n * layers) * (values[4] + values[5] + 0.3)
        return "\(n) notes × \(layers) = \(n * layers) samples, about \(Int(secs / 60))m \(Int(secs.truncatingRemainder(dividingBy: 60)))s"
    }

    // ---- sampling: play each note over MIDI, record it, trim it ------------------------------------

    func toggleRun() { if status != nil { stopped = true } else { Task { @MainActor in await run() } } }

    @MainActor
    private func run() async {
        let l = looper
        guard let m = l.registry[midiKey], let out = m.output, let dest = l.midi?.destination(out) else {
            return l.showToast(l.registry[midiKey].map { "“\($0.name)”: its output isn't connected" } ?? "Choose a MIDI instrument to sample (Shift + MIDI makes one)", warn: true)
        }
        guard let a = l.registry[audioKey], let inName = a.input else { return l.showToast("Choose an audio instrument with an input (Shift + Audio)", warn: true) }
        guard let input = l.input(named: inName), let cap = input.capture else { return l.showToast("“\(inName)” isn't connected", warn: true) }
        let ch = UInt8((m.channel - 1) & 15), notes = plan, vels = Self.vels[Int(values[3])] ?? [100]
        let length = values[4], tail = values[5], sr = input.sampleRate
        stopped = false
        status = "Starting…"
        var got: [Zone] = []
        var i = 0
        outer: for (layer, vel) in vels.enumerated() {
            for note in notes {
                if stopped || l.editorDraft !== self { break outer }
                i += 1
                status = "Sampling \(noteName(note))\(vels.count > 1 ? " v\(layer + 1)" : "") (\(i)/\(notes.count * vels.count))"
                let t0 = HostClock.now
                l.midi?.send([0x90 | ch, UInt8(note), UInt8(vel)], to: dest)
                try? await Task.sleep(nanoseconds: UInt64(length * 1e9))
                l.midi?.send([0x80 | ch, UInt8(note), 0], to: dest)
                try? await Task.sleep(nanoseconds: UInt64((tail + 0.25) * 1e9))
                let from = zk_capture_frame_at(cap, t0 - 0.05 + input.latency), n = Int((length + tail + 0.35) * sr)
                var r = input.read(from: from, frames: n)
                for _ in 0..<40 where !r.complete { try? await Task.sleep(nanoseconds: 50_000_000); r = input.read(from: from, frames: n) }
                if let z = Self.trim(r.left, r.right, sr) { got.append(Zone(root: note, layer: layer, left: z.0, right: z.1, sampleRate: sr)) }
            }
        }
        l.midi?.send([0xB0 | ch, 123, 0], to: dest)                 // all notes off, just in case
        let wasStopped = stopped
        status = nil
        if got.isEmpty { return l.showToast("Nothing was heard: check the MIDI instrument and the audio input", warn: true) }
        // New takes replace the notes already there at the same root and layer.
        zones = zones.filter { z in !got.contains { $0.root == z.root && $0.layer == z.layer } } + got
        normalise()
        l.showToast("\(got.count) notes sampled\(wasStopped ? " (stopped)" : "")")
    }

    /// From the first sound (a little before it) to where it dies away, with a short fade.
    static func trim(_ L: [Float], _ R: [Float], _ sr: Double) -> ([Float], [Float])? {
        var peak: Float = 0
        for i in 0..<L.count { peak = max(peak, abs(L[i]), abs(R[i])) }
        if peak < 0.003 { return nil }
        let on = peak * 0.05, off = peak * 0.001
        var a = 0
        while a < L.count && abs(L[a]) < on && abs(R[a]) < on { a += 1 }
        a = max(0, a - Int(sr * 0.004))
        var b = L.count - 1
        while b > a && abs(L[b]) < off && abs(R[b]) < off { b -= 1 }
        let len = max(1, b - a + 1), fadeN = min(len, Int(sr * 0.03))
        var l = Array(L[a..<a + len]), r = Array(R[a..<a + len])
        for i in 0..<fadeN { let g = Float(i) / Float(fadeN); l[len - 1 - i] *= g; r[len - 1 - i] *= g }
        return (l, r)
    }

    /// One gain for the whole instrument, so its loudest note peaks at -1 dBFS and dynamics stay.
    func normalise() {
        var peak: Float = 0
        for z in zones { for x in z.left { peak = max(peak, abs(x)) }; for x in z.right ?? [] { peak = max(peak, abs(x)) } }
        guard peak > 0 else { return }
        let g = 0.89 / peak
        if abs(g - 1) < 0.01 { return }
        zones = zones.map { z in Zone(root: z.root, layer: z.layer, left: z.left.map { $0 * g }, right: z.right?.map { $0 * g }, sampleRate: z.sampleRate) }
    }

    func drop(_ urls: [URL]) {
        var next = 60, unnamed = 0
        for u in urls where audioFileExtensions.contains(u.pathExtension.lowercased()) {
            guard let a = AudioFileReader.read(u) else { looper.showToast("Couldn't read “\(u.lastPathComponent)”", warn: true); continue }
            var root = noteFromName(u.lastPathComponent)
            if root == nil { root = next; next += 1; unnamed += 1 }
            zones.removeAll { $0.root == root! && $0.layer == 0 }
            zones.append(Zone(root: root!, layer: 0, left: a.left, right: a.right, sampleRate: a.sampleRate))
        }
        normalise()
        if unnamed > 0 { looper.showToast("\(unnamed) file\(unnamed > 1 ? "s" : "") had no note in the name: put on C4 upwards", warn: true) }
    }

    func audition(_ z: Zone) { Audition.play(left: z.left, right: z.right, sampleRate: z.sampleRate) }

    // ---- saving ----------------------------------------------------------------------------------------

    func save() {
        let n = name.trimmingCharacters(in: .whitespaces).map { "\\/:*?\"<>|".contains($0) ? "-" : String($0) }.joined()
        if n.isEmpty { return looper.showToast("Give the instrument a name", warn: true) }
        if zones.isEmpty { return looper.showToast("Sample some notes, or drop files, first", warn: true) }
        if n != from && looper.registry["smp:\(n)"] != nil { return looper.showToast("There's already an instrument called “\(n)”", warn: true) }
        let dir = looper.session.folder.appendingPathComponent("Instruments/\(n).zinst"), samples = dir.appendingPathComponent("samples")
        let fm = FileManager.default
        do {
            try? fm.removeItem(at: samples)
            try fm.createDirectory(at: samples, withIntermediateDirectories: true)
            // Spread the zones across the keyboard: each from halfway to the root below to halfway to
            // the next, per velocity layer.
            let layers = (zones.map(\.layer).max() ?? 0) + 1
            var out: [[String: Any]] = []
            var k = 0
            for layer in 0..<layers {
                let zs = zones.filter { $0.layer == layer }.sorted { $0.root < $1.root }
                for (i, z) in zs.enumerated() {
                    let lo = i == 0 ? 0 : (zs[i - 1].root + z.root) / 2 + 1
                    let hi = i == zs.count - 1 ? 127 : (z.root + zs[i + 1].root) / 2
                    let velLo = 1 + (layer * 127) / layers, velHi = ((layer + 1) * 127) / layers
                    k += 1
                    let file = String(format: "%02d-%@-v%d.wav", k, noteName(z.root).replacingOccurrences(of: "#", with: "s"), velLo)
                    try WavFile.write32(samples.appendingPathComponent(file), left: z.left, right: z.right, sampleRate: z.sampleRate)
                    out.append(["file": file, "root": z.root, "lo": lo, "hi": hi, "velLo": velLo, "velHi": velHi])
                }
            }
            let json: [String: Any] = ["format": "zerkit-instrument", "version": 1, "name": n, "octave": Int(values[7]), "release": values[6], "zones": out]
            try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted]).write(to: dir.appendingPathComponent("instrument.json"), options: .atomic)
            if let from, from != n { looper.registry.remove("smp:\(from)") }
            if let d = Instruments.readInstrument(dir) {
                if let old = looper.registry[d.key], let s = old.samples { looper.audio.retire(s) }
                looper.registry.add(d)
                if looper.presetOn[d.key] == nil { looper.presetOn[d.key] = true }
                looper.registry.load(d.key)
                for t in 0..<Looper.trackCount where looper.audio.instruments[t] == d.key { looper.audio.setInstrument(t, d.key) }
            }
            looper.showToast("Saved · \(n)")
            looper.editor = nil
        } catch {
            looper.showToast("Couldn't save: \(error.localizedDescription)", warn: true)
        }
    }
}

extension Looper {
    /// The instrument maker, while it's open.
    var editorDraft: InstrumentDraft? { if case .instrument(let d) = editor { return d }; return nil }
}

struct InstrumentEditor: View {
    @EnvironmentObject var looper: Looper
    @ObservedObject var draft: InstrumentDraft
    @State private var dropping = false

    var body: some View {
        let midis = looper.registry.all.filter { $0.kind == .midi }, auds = looper.registry.all.filter { $0.kind == .audio }
        VStack(alignment: .leading, spacing: 12) {
            EditorHead(name: $draft.name, placeholder: "Name, e.g. Moog Bass", save: draft.save)
            HStack(spacing: 10) {
                Text("Sample").foregroundStyle(Theme.c(Theme.muted))
                Picker("", selection: $draft.midiKey) {
                    if midis.isEmpty { Text("No MIDI instruments").tag("") }
                    ForEach(midis, id: \.key) { Text($0.name).tag($0.key) }
                }.labelsHidden().frame(maxWidth: 180)
                Text("through").foregroundStyle(Theme.c(Theme.muted))
                Picker("", selection: $draft.audioKey) {
                    if auds.isEmpty { Text("No audio instruments").tag("") }
                    ForEach(auds, id: \.key) { Text($0.name).tag($0.key) }
                }.labelsHidden().frame(maxWidth: 180)
                Button(draft.status == nil ? "▶ Sample" : "■ Stop") { draft.toggleRun() }
                Text(draft.status ?? draft.summary).font(.system(size: 12)).foregroundStyle(Theme.c(draft.status == nil ? Theme.muted : Theme.accent)).lineLimit(1)
            }
            HStack(spacing: PanelView.gap) {
                ForEach(0..<8, id: \.self) { k in
                    VStack(spacing: 2) {
                        Knob(value: draft.fraction(k), color: Theme.accent, size: 40, dflt: draft.fraction(k), set: { draft.setFraction(k, $0) })
                        Text(InstrumentDraft.settings[k].name.uppercased()).font(.system(size: 9)).foregroundStyle(Theme.c(Theme.muted))
                        Text(draft.label(k)).font(.mono(11, .semibold)).foregroundStyle(Theme.c(Theme.text))
                    }.frame(maxWidth: .infinity)
                }
            }
            Scroll {
                let sorted = draft.zones.enumerated().sorted { $0.element.layer != $1.element.layer ? $0.element.layer < $1.element.layer : $0.element.root < $1.element.root }
                FlowRow(sorted.map(\.offset)) { i in
                    let z = draft.zones[i]
                    HStack(spacing: 4) {
                        Text(noteName(z.root) + (Int(draft.values[3]) > 1 || draft.zones.contains { $0.layer > 0 } ? " v\(z.layer + 1)" : "")).font(.mono(11, .semibold))
                        Button { draft.zones.remove(at: i) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }.buttonStyle(.plain)
                    }
                    .foregroundStyle(Theme.c(Theme.text))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Capsule().fill(Theme.c(Theme.panel2)))
                    .overlay(Capsule().strokeBorder(Theme.c(Theme.line)))
                    .onTapGesture { draft.audition(z) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.c(Theme.bg)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.c(dropping ? Theme.accent : Theme.line), style: StrokeStyle(lineWidth: 1, dash: [4])))
            .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                let group = DispatchGroup()
                var urls: [URL] = []
                for p in providers {
                    group.enter()
                    _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { urls.append(u) } }; group.leave() }
                }
                group.notify(queue: .main) { draft.drop(urls) }
                return true
            }
        }
    }
}

/// Chips that wrap onto new lines.
struct FlowRow<Content: View>: View {
    let items: [Int]
    let content: (Int) -> Content
    init(_ items: [Int], @ViewBuilder content: @escaping (Int) -> Content) { self.items = items; self.content = content }
    var body: some View {
        FlowLayout(spacing: 6) { ForEach(items, id: \.self) { content($0) } }.padding(8)
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > w && x > 0 { x = 0; y += row + spacing; row = 0 }
            x += sz.width + spacing
            row = max(row, sz.height)
        }
        return CGSize(width: w, height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX && x > bounds.minX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            row = max(row, sz.height)
        }
    }
}
