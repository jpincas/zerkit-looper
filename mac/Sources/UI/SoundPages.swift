import SwiftUI

/// The sound buttons' page: the selected track's sound, with its own settings. A sampled
/// instrument: its octave, release and samples; a kit: its grooves; a plugin: its board; an audio
/// instrument: its input; a MIDI instrument: its output, channel and keyboard. The lists of every
/// sound (switching them in and out, making and editing them) are in Settings.
struct SoundPage: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        let l = looper, d = l.inst(l.engine.selected)
        switch d.kind {
        case .synth: SynthPage()
        case .kit: CardsView(cards: l.grooveCards)
        case .sampled: InstrumentPage(def: d)
        case .audio: AudioPage(def: d)
        case .midi: MidiPage(def: d)
        }
    }
}

/// The name of the sound, in its colour, and (for the ones you can change) the way to its editor.
private struct SoundHead: View {
    let def: InstrumentDef
    var note: String = ""
    var edit: (() -> Void)?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(def.name).font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.c(def.color)).lineLimit(1)
            if !note.isEmpty { Text(note).font(.system(size: 12)).foregroundStyle(Theme.c(Theme.muted)) }
            Spacer()
            if let edit {
                Button(action: edit) {
                    Image(systemName: "pencil").font(.system(size: 12)).foregroundStyle(Theme.c(Theme.text))
                        .frame(width: 30, height: 30).background(Circle().fill(Theme.c(Theme.panel2)))
                        .overlay(Circle().strokeBorder(Theme.c(Theme.line)))
                }.buttonStyle(.plain)
            }
        }
    }
}

/// A labelled control in a page's row of settings.
private struct Setting<Content: View>: View {
    let label: String
    var value: String = ""
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 6) {
            content()
            Text(label.uppercased()).font(.system(size: 10)).tracking(0.6).foregroundStyle(Theme.c(Theme.muted))
            if !value.isEmpty { Text(value).font(.mono(12, .semibold)).foregroundStyle(Theme.c(Theme.text)) }
        }
        .frame(minWidth: 96)
        .padding(.vertical, 12).padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.c(Theme.panel2)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.c(Theme.line)))
    }
}

/// A picker that shows as plain text in snapshots (which can't draw menus).
private struct Choice: View {
    @Environment(\.snapshot) private var snapshot
    let options: [(tag: String, label: String)]
    let selection: String
    let set: (String) -> Void
    var body: some View {
        if snapshot {
            Text(options.first { $0.tag == selection }?.label ?? "—").font(.system(size: 13)).foregroundStyle(Theme.c(Theme.text))
        } else {
            Picker("", selection: Binding(get: { selection }, set: set)) {
                ForEach(options, id: \.tag) { Text($0.label).tag($0.tag) }
            }.labelsHidden().frame(maxWidth: 260)
        }
    }
}

// ---- sampled instruments --------------------------------------------------------------------------

struct InstrumentPage: View {
    @EnvironmentObject var looper: Looper
    let def: InstrumentDef

    /// Release: 0.02-4 s, even by ear (exponential).
    static func release(_ x: Double) -> Double { 0.02 * pow(200, x) }
    static func releaseKnob(_ r: Double) -> Double { max(0, min(1, log(r / 0.02) / log(200))) }

    var body: some View {
        let l = looper, t = l.engine.selected, oct = l.octaves[t]
        VStack(alignment: .leading, spacing: 16) {
            SoundHead(def: def, note: def.builtIn ? "" : "yours",
                      edit: def.builtIn ? nil : { l.editor = .instrument(InstrumentDraft(looper: l, key: def.key)) })
            HStack(alignment: .top, spacing: PanelView.gap) {
                Setting(label: "Octave", value: "C\(oct)–B\(oct + 1)") {
                    HStack(spacing: 8) {
                        step("chevron.down") { l.octave(-1) }
                        Text("C\(oct)").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.c(Theme.text)).frame(width: 46)
                        step("chevron.up") { l.octave(1) }
                    }.frame(height: 52)
                }
                Setting(label: "Release", value: String(format: def.release < 1 ? "%.2f s" : "%.1f s", def.release)) {
                    Knob(value: Self.releaseKnob(def.release), color: def.color, size: 52, dflt: Self.releaseKnob(0.5),
                         set: { l.setRelease(def.key, Self.release($0)) })
                }
                Spacer()
            }
            ZoneMap(def: def, from: l.baseNote(t)).frame(maxHeight: .infinity)
        }
    }

    private func step(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.c(Theme.text))
                .frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 7).fill(Theme.c(Theme.pad)))
        }.buttonStyle(.plain)
    }
}

/// An instrument's samples across the keyboard: a bar per sample over the notes it plays (a row
/// per velocity layer, loud at the top), a dot on the note it was recorded at, and the part of the
/// keyboard the track's keys play outlined.
struct ZoneMap: View {
    let def: InstrumentDef
    let from: Int

    var body: some View {
        Canvas { ctx, size in
            let zones = def.zoneFiles
            let lo = 21, hi = 108, n = CGFloat(hi - lo + 1)
            let kw = size.width / n, pianoH: CGFloat = 34, mapH = size.height - pianoH - 8
            func x(_ note: Int) -> CGFloat { CGFloat(note - lo) * kw }
            let layers = Array(Set(zones.map(\.velLo))).sorted(by: >)
            let rowH = layers.isEmpty ? mapH : min(64, (mapH - CGFloat(layers.count - 1) * 4) / CGFloat(layers.count))
            let color = Color(hex: def.color)

            // The keys the track plays: two octaves from its octave.
            let span = CGRect(x: x(from), y: 0, width: kw * 24, height: size.height)
            ctx.fill(Path(roundedRect: span, cornerRadius: 6), with: .color(color.opacity(0.08)))
            ctx.stroke(Path(roundedRect: span.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 6), with: .color(color.opacity(0.5)), lineWidth: 1)

            for z in zones {
                guard let row = layers.firstIndex(of: z.velLo) else { continue }
                let y = CGFloat(row) * (rowH + 4)
                let a = max(lo, z.lo), b = min(hi, z.hi)
                if b < a { continue }
                let r = CGRect(x: x(a) + 1, y: y, width: x(b + 1) - x(a) - 2, height: rowH)
                ctx.fill(Path(roundedRect: r, cornerRadius: 4), with: .color(color.opacity(0.3)))
                ctx.stroke(Path(roundedRect: r, cornerRadius: 4), with: .color(color.opacity(0.7)), lineWidth: 1)
                if z.root >= lo && z.root <= hi {
                    let c = CGPoint(x: x(z.root) + kw / 2, y: y + rowH / 2)
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(color))
                }
            }

            // The piano under it, C labelled.
            let py = size.height - pianoH
            for note in lo...hi where ![1, 3, 6, 8, 10].contains(note % 12) {
                let w = note % 12 == 4 || note % 12 == 11 ? kw : kw * 2
                let r = CGRect(x: x(note) - (note % 12 == 0 || note % 12 == 5 || note == lo ? 0 : kw / 2), y: py, width: w, height: pianoH)
                ctx.fill(Path(roundedRect: r.insetBy(dx: 0.5, dy: 0), cornerRadius: 2), with: .color(Color(hex: "#d9dce3")))
            }
            for note in lo...hi where [1, 3, 6, 8, 10].contains(note % 12) {
                ctx.fill(Path(roundedRect: CGRect(x: x(note), y: py, width: kw, height: pianoH * 0.6), cornerRadius: 1.5), with: .color(Color(hex: "#1b1e24")))
            }
            for note in stride(from: 24, through: hi, by: 12) {
                ctx.draw(Text("C\(note / 12 - 1)").font(.system(size: 9)).foregroundColor(Color(hex: "#5d6471")),
                         at: CGPoint(x: x(note) + kw, y: py + pianoH - 7))
            }
        }
    }
}

// ---- audio and MIDI instruments --------------------------------------------------------------------

struct AudioPage: View {
    @EnvironmentObject var looper: Looper
    let def: InstrumentDef
    var body: some View {
        let l = looper
        var inputs = AudioInputs.names()
        if let i = def.input, !inputs.contains(i) { inputs.insert(i, at: 0) }
        let connected = def.input.map { AudioInputs.names().contains($0) } ?? false
        return VStack(alignment: .leading, spacing: 16) {
            SoundHead(def: def, note: def.input == nil ? "no input" : connected ? "" : "not connected",
                      edit: { l.editor = .audio(AudioDraft(looper: l, key: def.key)) })
            HStack(spacing: PanelView.gap) {
                Setting(label: "Input") {
                    Choice(options: inputs.isEmpty ? [("", "No audio inputs")] : inputs.map { ($0, $0) }, selection: def.input ?? "") {
                        l.setAudioInput(def.key, $0.isEmpty ? nil : $0)
                    }.frame(height: 30)
                }
                Spacer()
            }
            Spacer()
        }
    }
}

struct MidiPage: View {
    @EnvironmentObject var looper: Looper
    let def: InstrumentDef
    var body: some View {
        let l = looper
        let notCircuit = { (n: String) in !Circuit.isCircuit(n) && !n.lowercased().contains("circuit") }
        var outs = (l.midi?.destinations.map(\.name) ?? []).filter(notCircuit)
        if let o = def.output, !outs.contains(o) { outs.insert(o, at: 0) }
        let ins = (l.midi?.sources.map(\.name) ?? []).filter(notCircuit)
        let connected = def.output.map { l.midi?.destination($0) != nil } ?? false
        return VStack(alignment: .leading, spacing: 16) {
            SoundHead(def: def, note: def.output == nil ? "no output" : connected ? "" : "not connected",
                      edit: { l.editor = .midi(MidiDraft(looper: l, key: def.key)) })
            HStack(spacing: PanelView.gap) {
                Setting(label: "Output") {
                    Choice(options: outs.isEmpty ? [("", "No MIDI outputs")] : outs.map { ($0, $0) }, selection: def.output ?? "") {
                        v in l.setMidiInstrument(def.key) { d in d.output = v.isEmpty ? nil : v }
                    }.frame(height: 30)
                }
                Setting(label: "Channel") {
                    Choice(options: (1...16).map { ("\($0)", "\($0)") }, selection: "\(def.channel)") {
                        v in l.setMidiInstrument(def.key) { d in d.channel = Int(v) ?? 1 }
                    }.frame(height: 30)
                }
                Setting(label: "Keyboard") {
                    Choice(options: [("", "Any")] + ins.map { ($0, $0) }, selection: def.input ?? "") {
                        v in l.setMidiInstrument(def.key) { d in d.input = v.isEmpty ? nil : v }
                    }.frame(height: 30)
                }
                Spacer()
            }
            Spacer()
        }
    }
}

extension Looper {
    /// A sampled instrument's release (its page): kept on this Mac, heard on the next notes.
    func setRelease(_ key: String, _ r: Double) {
        guard let d = registry[key] else { return }
        d.release = max(0.02, min(4, r))
        UserDefaults.standard.set(d.release, forKey: "release.\(key)")
        audio.sendRelease(key)
        objectWillChange.send()
    }

    /// An audio instrument's input (its page), for every track playing it.
    func setAudioInput(_ key: String, _ input: String?) {
        guard let d = registry[key] else { return }
        d.input = input
        saveAudioInstruments()
        for t in 0..<Self.trackCount where audio.instruments[t] == key { connectAudioInput(t) }
        objectWillChange.send()
    }

    /// Changes a MIDI instrument's settings (its page).
    func setMidiInstrument(_ key: String, _ change: (InstrumentDef) -> Void) {
        guard let d = registry[key] else { return }
        releaseAll(prefix: "")                       // no notes left hanging on the old output or channel
        change(d)
        saveMidiInstruments()
        objectWillChange.send()
    }
}
