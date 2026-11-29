import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// An editor open in the pad area (instead of its page's cards).
enum Editor {
    case kit(KitDraft)
    case audio(AudioDraft)
    case midi(MidiDraft)
    case instrument(InstrumentDraft)
}

/// Plays a file to hear it (editors), outside the looper's sound.
enum Audition {
    private static var player: AVAudioPlayer?
    static func play(_ url: URL) {
        player?.stop()
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
    }
    static func play(left: [Float], right: [Float]?, sampleRate: Double) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zerkit-audition.wav")
        try? WavFile.write32(url, left: Array(left.prefix(Int(sampleRate * 2.5))), right: right.map { Array($0.prefix(Int(sampleRate * 2.5))) }, sampleRate: sampleRate)
        play(url)
    }
}

let audioFileExtensions: Set<String> = ["wav", "wave", "aif", "aiff", "mp3", "m4a", "aac", "flac", "ogg", "opus", "caf"]

/// A pad's label from its file name: "03 Snare Tight.wav" -> "Snare Tight".
func labelFor(_ fileName: String) -> String {
    var s = (fileName as NSString).deletingPathExtension
    if let r = s.range(of: #"^[\d\s._-]+(?=\D)"#, options: .regularExpression) { s.removeSubrange(r) }
    return String(s.prefix(40)).isEmpty ? fileName : String(s.prefix(40))
}

// ---- kits -----------------------------------------------------------------------------------------

/// The kit editor (kitpage.js): 16 pads laid out as on the Circuit (1-8 along the bottom). Drop
/// audio files onto pads, click a pad to hear it, drag one pad onto another to swap them, ✕ to
/// clear, then save it named. Built-in kits are edited as a copy.
final class KitDraft: ObservableObject {
    struct Pad { var label: String; var url: URL; var peaks: [Float] }
    unowned let looper: Looper
    @Published var name: String
    let from: String?                  // the kit it came from (in the projects folder), if any
    @Published var pads: [Pad?]
    @Published var replace: String?

    init(looper: Looper, key: String?) {
        self.looper = looper
        let d = key.flatMap { looper.registry[$0] }
        name = d?.name ?? ""
        from = d?.builtIn == false ? d?.name : nil
        pads = (0..<KIT.count).map { i in
            guard let d, i < d.padFiles.count, let p = d.padFiles[i] else { return nil }
            return Pad(label: p.label, url: p.url, peaks: KitDraft.peaks(p.url))
        }
    }

    static func peaks(_ url: URL, n: Int = 80) -> [Float] {
        guard let a = AudioFileReader.read(url), !a.left.isEmpty else { return [] }
        let step = Double(a.left.count) / Double(n)
        return (0..<n).map { i in a.left[Int(Double(i) * step)..<min(a.left.count, Int(Double(i + 1) * step))].reduce(0) { max($0, abs($1)) } }
    }

    /// Files dropped on pad i: the first there, the rest on the empty pads after it.
    func drop(_ urls: [URL], at i: Int) {
        let files = urls.filter { audioFileExtensions.contains($0.pathExtension.lowercased()) }
        if files.isEmpty { return looper.showToast("Drop audio files (WAV, AIFF, MP3, M4A, FLAC)", warn: true) }
        var targets = [i]
        var k = i + 1
        while k < KIT.count && targets.count < files.count { if pads[k] == nil { targets.append(k) }; k += 1 }
        if targets.count < files.count { looper.showToast("Only \(targets.count) of \(files.count) files fitted", warn: true) }
        for (n, t) in targets.enumerated() { pads[t] = Pad(label: labelFor(files[n].lastPathComponent), url: files[n], peaks: Self.peaks(files[n])) }
    }

    func swap(_ a: Int, _ b: Int) { pads.swapAt(a, b) }

    func save() {
        let n = name.trimmingCharacters(in: .whitespaces).map { "\\/:*?\"<>|".contains($0) ? "-" : String($0) }.joined()
        if n.isEmpty { return looper.showToast("Give the kit a name", warn: true) }
        let root = looper.session.folder.appendingPathComponent("Kits"), dir = root.appendingPathComponent("\(n).zkit")
        let samples = dir.appendingPathComponent("samples"), fm = FileManager.default
        if n != from && replace != n && fm.fileExists(atPath: dir.path) { replace = n; return }
        do {
            try fm.createDirectory(at: samples, withIntermediateDirectories: true)
            var json: [Any] = []
            var keep = Set<String>()
            for p in pads {
                guard let p else { json.append(NSNull()); continue }
                var file = p.url.lastPathComponent
                if p.url.deletingLastPathComponent().standardizedFileURL != samples.standardizedFileURL {
                    file = "\(String(Int(Date().timeIntervalSince1970 * 1000), radix: 36))-\(UUID().uuidString.prefix(4).lowercased()).\(p.url.pathExtension.lowercased())"
                    try fm.copyItem(at: p.url, to: samples.appendingPathComponent(file))
                }
                keep.insert(file)
                json.append(["file": file, "label": p.label])
            }
            for f in (try? fm.contentsOfDirectory(atPath: samples.path)) ?? [] where !keep.contains(f) { try? fm.removeItem(at: samples.appendingPathComponent(f)) }
            let data = try JSONSerialization.data(withJSONObject: ["format": "zerkit-kit", "version": 1, "name": n, "pads": json], options: [.prettyPrinted])
            try data.write(to: dir.appendingPathComponent("kit.json"), options: .atomic)
            looper.reloadKit(dir, name: n)
            looper.showToast("Kit saved · \(n)")
            looper.editor = nil
        } catch {
            looper.showToast("Couldn't save kit: \(error.localizedDescription)", warn: true)
        }
    }
}

struct KitEditor: View {
    @EnvironmentObject var looper: Looper
    @ObservedObject var draft: KitDraft
    @State private var target: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            EditorHead(name: $draft.name, placeholder: "Kit name", replace: draft.replace, save: draft.save)
            GeometryReader { g in
                let w = (g.size.width - 7 * PanelView.gap) / 8, h = (g.size.height - PanelView.gap) / 2
                VStack(spacing: PanelView.gap) {
                    ForEach([1, 0], id: \.self) { row in
                        HStack(spacing: PanelView.gap) {
                            ForEach(0..<8, id: \.self) { c in pad(row * 8 + c).frame(width: w, height: h) }
                        }
                    }
                }
            }
        }
    }

    private func pad(_ i: Int) -> some View {
        let p = draft.pads[i]
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8).fill(Theme.c(p == nil ? Theme.bg : Theme.pad))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.c(target == i ? Theme.accent : Theme.line), lineWidth: target == i ? 2 : 1))
            if let p {
                Canvas { ctx, size in
                    let n = p.peaks.count
                    guard n > 0 else { return }
                    var path = Path()
                    for (k, v) in p.peaks.enumerated() {
                        let x = CGFloat(k) / CGFloat(n) * size.width, bar = max(1, CGFloat(v) * size.height * 0.8)
                        path.addRect(CGRect(x: x, y: (size.height - bar) / 2, width: max(1, size.width / CGFloat(n) - 0.5), height: bar))
                    }
                    ctx.fill(path, with: .color(.white.opacity(0.22)))
                }
                .padding(.horizontal, 6).padding(.vertical, 22)
            }
            Text("\(i + 1)").font(.mono(10)).foregroundStyle(Theme.c(Theme.muted)).padding(6)
            VStack(alignment: .leading) {
                Spacer()
                Text(p?.label ?? KIT[i].name).font(.system(size: 11, weight: p == nil ? .regular : .semibold))
                    .foregroundStyle(Theme.c(p == nil ? "#4d5462" : Theme.text)).lineLimit(1)
            }.padding(6)
            if p != nil {
                Button { draft.pads[i] = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.c(Theme.muted)).frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .topTrailing).padding(4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if let p { Audition.play(p.url) } }
        .onDrag { NSItemProvider(object: "zerkit-pad:\(i)" as NSString) }
        .onDrop(of: [.fileURL, .plainText], isTargeted: Binding(get: { target == i }, set: { target = $0 ? i : (target == i ? nil : target) })) { providers in
            handle(providers, at: i)
        }
    }

    private func handle(_ providers: [NSItemProvider], at i: Int) -> Bool {
        if let p = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) && !$0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
            _ = p.loadObject(ofClass: NSString.self) { s, _ in
                guard let s = s as? String, s.hasPrefix("zerkit-pad:"), let j = Int(s.dropFirst(11)) else { return }
                DispatchQueue.main.async { draft.swap(i, j) }
            }
            return true
        }
        let group = DispatchGroup()
        var urls: [URL] = []
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { u, _ in
                if let u { DispatchQueue.main.async { urls.append(u) } }
                group.leave()
            }
        }
        group.notify(queue: .main) { draft.drop(urls.sorted { $0.lastPathComponent < $1.lastPathComponent }, at: i) }
        return true
    }
}

/// An editor's head: the name box, Back and Save.
struct EditorHead<Extra: View>: View {
    @EnvironmentObject var looper: Looper
    @Binding var name: String
    let placeholder: String
    var replace: String?
    let save: () -> Void
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        HStack(spacing: 10) {
            TextField(placeholder, text: $name)
                .textFieldStyle(.plain).font(.system(size: 14))
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.c(Theme.bg)))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.c(Theme.line)))
                .frame(maxWidth: 280)
                .onSubmit(save)
            extra()
            if let r = replace { Text("“\(r)” exists: Save again to replace it").font(.system(size: 12)).foregroundStyle(Theme.c(Theme.accent)) }
            Spacer()
            Button("Back") { looper.editor = nil }
            Button(replace == nil ? "Save" : "Replace", action: save).keyboardShortcut(.defaultAction)
        }
    }
}

extension EditorHead where Extra == EmptyView {
    init(name: Binding<String>, placeholder: String, replace: String? = nil, save: @escaping () -> Void) {
        self.init(name: name, placeholder: placeholder, replace: replace, save: save, extra: { EmptyView() })
    }
}

extension Looper {
    /// A kit just saved: (re)load it as an instrument.
    func reloadKit(_ dir: URL, name: String) {
        guard let d = Instruments.readKit(dir, fallbackName: name) else { return }
        if let old = registry[d.key], let s = old.samples { audio.retire(s) }
        registry.add(d)
        if kitOn[d.key] == nil { kitOn[d.key] = true }
        for t in 0..<Self.trackCount where audio.instruments[t] == d.key { audio.setInstrument(t, d.key) }
        registry.load(d.key)
    }
}

// ---- audio instruments ------------------------------------------------------------------------------

/// An audio instrument: a name and an input (audioinst.js).
final class AudioDraft: ObservableObject {
    unowned let looper: Looper
    let from: String?
    @Published var name: String
    @Published var input: String
    let inputs: [String]

    init(looper: Looper, key: String?) {
        self.looper = looper
        let d = key.flatMap { looper.registry[$0] }
        from = d?.name
        name = d?.name ?? ""
        var list = AudioInputs.names()
        if let i = d?.input, !list.contains(i) { list.insert(i, at: 0) }
        inputs = list
        input = d?.input ?? list.first ?? ""
    }

    func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return looper.showToast("Give it a name", warn: true) }
        let key = "audio:\(n)"
        if looper.registry[key] != nil && n != from { return looper.showToast("There's already one called “\(n)”", warn: true) }
        if let from, from != n {                        // renamed: tracks using it follow
            let old = "audio:\(from)"
            looper.registry.remove(old)
            looper.audioOn[key] = looper.audioOn[old] ?? true
            looper.audioOn[old] = nil
            for t in 0..<Looper.trackCount where looper.audio.instruments[t] == old { looper.audio.setInstrument(t, key) }
        }
        let d = looper.registry[key] ?? InstrumentDef(key: key, name: n, color: colorFor(n, ["#c9d46a", "#e0a95a", "#6ad4b8", "#d48ae0", "#8ab4f8", "#e07a7a"], seed: 3), kind: .audio)
        d.input = input.isEmpty ? nil : input
        looper.registry.add(d)
        if looper.audioOn[key] == nil { looper.audioOn[key] = true }
        looper.saveAudioInstruments()
        for t in 0..<Looper.trackCount where looper.audio.instruments[t] == key { looper.connectAudioInput(t) }
        looper.showToast("Saved · \(n)")
        looper.editor = nil
    }
}

struct AudioEditor: View {
    @ObservedObject var draft: AudioDraft
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            EditorHead(name: $draft.name, placeholder: "Name, e.g. CP88", save: draft.save)
            HStack {
                Text("Input").foregroundStyle(Theme.c(Theme.muted))
                Picker("", selection: $draft.input) {
                    if draft.inputs.isEmpty { Text("No audio inputs").tag("") }
                    ForEach(draft.inputs, id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(maxWidth: 360)
            }
            Spacer()
        }
    }
}

// ---- MIDI instruments -------------------------------------------------------------------------------

/// A MIDI instrument: a name, an output and channel, and optionally its own keyboard (midiinst.js).
final class MidiDraft: ObservableObject {
    unowned let looper: Looper
    let from: String?
    @Published var name: String
    @Published var output: String
    @Published var channel: Int
    @Published var input: String
    let outputs: [String]
    let inputs: [String]

    init(looper: Looper, key: String?) {
        self.looper = looper
        let d = key.flatMap { looper.registry[$0] }
        from = d?.name
        name = d?.name ?? ""
        let notCircuit = { (n: String) in !Circuit.isCircuit(n) && !n.lowercased().contains("circuit") }
        var outs = (looper.midi?.destinations.map(\.name) ?? []).filter(notCircuit)
        if let o = d?.output, !outs.contains(o) { outs.insert(o, at: 0) }
        outputs = outs
        output = d?.output ?? outs.first ?? ""
        channel = d?.channel ?? 1
        inputs = (looper.midi?.sources.map(\.name) ?? []).filter(notCircuit)
        input = d?.input ?? ""
    }

    func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return looper.showToast("Give it a name", warn: true) }
        let key = "midi:\(n)"
        if looper.registry[key] != nil && n != from { return looper.showToast("There's already one called “\(n)”", warn: true) }
        if let from, from != n {
            let old = "midi:\(from)"
            looper.registry.remove(old)
            looper.midiOn[key] = looper.midiOn[old] ?? true
            looper.midiOn[old] = nil
            for t in 0..<Looper.trackCount where looper.audio.instruments[t] == old { looper.audio.setInstrument(t, key) }
        }
        looper.registerMidiInstrument(name: n, output: output.isEmpty ? nil : output, channel: channel, input: input.isEmpty ? nil : input)
        looper.saveMidiInstruments()
        looper.showToast("Saved · \(n)")
        looper.editor = nil
    }
}

struct MidiEditor: View {
    @ObservedObject var draft: MidiDraft
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            EditorHead(name: $draft.name, placeholder: "Name, e.g. Minilogue", save: draft.save)
            HStack(spacing: 18) {
                HStack {
                    Text("Output").foregroundStyle(Theme.c(Theme.muted))
                    Picker("", selection: $draft.output) {
                        if draft.outputs.isEmpty { Text("No MIDI outputs").tag("") }
                        ForEach(draft.outputs, id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().frame(maxWidth: 260)
                }
                HStack {
                    Text("Channel").foregroundStyle(Theme.c(Theme.muted))
                    Picker("", selection: $draft.channel) { ForEach(1...16, id: \.self) { Text("\($0)").tag($0) } }.labelsHidden().frame(width: 70)
                }
                HStack {
                    Text("Keyboard").foregroundStyle(Theme.c(Theme.muted))
                    Picker("", selection: $draft.input) {
                        Text("Any").tag("")
                        ForEach(draft.inputs, id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().frame(maxWidth: 220)
                }
            }
            Spacer()
        }
    }
}

// ---- the page area while an editor is open ------------------------------------------------------------

struct EditorView: View {
    let editor: Editor
    var body: some View {
        switch editor {
        case .kit(let d): KitEditor(draft: d)
        case .audio(let d): AudioEditor(draft: d)
        case .midi(let d): MidiEditor(draft: d)
        case .instrument(let d): InstrumentEditor(draft: d)
        }
    }
}
