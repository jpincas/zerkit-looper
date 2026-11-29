import AppKit
import SwiftUI

/// Settings (the cog): pages of settings in the pad area (settings.js). While it's open the track
/// buttons pick the page; ▲ ▼ (Octave, the arrow keys or the master filter knob) choose a row, Play
/// (Enter) does the row's thing and Clear track (⌫) deletes it, pressed twice.
///   Templates:   the stock setup and yours; Play makes the chosen one the default.
///   Instruments, Kits, Audio, MIDI: every sound of that kind, as cards (and pads): a tap puts it
///                in or out of its sound button's steps; ✎ edits it; ＋ makes a new one.
///   MIDI in:     which MIDI input plays the selected track (all, or one) and on which channel.
///   Monitor:   every MIDI message coming in, newest first; Clear track empties it.
///   Folder:    where projects, kits and instruments are kept.
final class SettingsModel: ObservableObject {
    static let pages = ["Templates", "Instruments", "Kits", "Audio", "MIDI", "MIDI in", "Monitor", "Folder"]
    static let templates = 0, midiIn = 5, monitorPage = 6, folder = 7
    unowned let looper: Looper
    @Published var sel = 0
    @Published var confirmDelete: String?
    @Published var monitor: [(text: String, port: String, why: String?)] = []

    init(looper: Looper) {
        self.looper = looper
        looper.midiMonitor = { [weak self] m, port in self?.log(m, port) }
    }

    var page: Int { looper.settingsPage }

    // ---- Templates ----
    struct TRow { let name: String?; let label: String; let when: String; let colors: [String]; let tempo: Int }
    var templateRows: [TRow] {
        let reg = looper.registry
        return [TRow(name: nil, label: "Stock setup", when: "built in", colors: looper.defaults.map { reg[$0]?.color ?? "#888888" }, tempo: 120)]
            + Templates.list.map { t in
                TRow(name: t.name, label: t.name, when: Session.ago(t.savedAt),
                     colors: (t.json["tracks"] as? [[String: Any]] ?? []).map { reg[$0["instrument"] as? String ?? ""]?.color ?? "#888888" },
                     tempo: Int(t.json["tempo"] as? Double ?? 120))
            }
    }
    func isDefault(_ r: TRow) -> Bool { r.name == Templates.defaultName }
    func makeDefault(_ i: Int) {
        let rows = templateRows
        guard i < rows.count else { return }
        let name = isDefault(rows[i]) ? nil : rows[i].name
        Templates.setDefault(name)
        looper.showToast(name.map { "New projects start from “\($0)”" } ?? "New projects start from the stock setup")
        objectWillChange.send()
    }
    func removeTemplate(_ i: Int) {
        let rows = templateRows
        guard i < rows.count else { return }
        guard let n = rows[i].name else { return looper.showToast("The stock setup is built in: it can't be deleted", warn: true) }
        if confirmDelete != n { confirmDelete = n; return }
        Templates.remove(n)
        confirmDelete = nil
        sel = min(sel, templateRows.count - 1)
        looper.showToast("Deleted · \(n)")
    }

    // ---- MIDI ----
    struct MItem { let pad: Int; let input: String??; let channel: Int? }   // input: .some(nil) = all inputs
    var midiItems: [MItem] {
        var names = (looper.midi?.sources.map(\.name) ?? []).filter { looper.whyIgnored($0, 0xF0) == nil || $0 == looper.midiIn.input }
        names.removeAll { Circuit.isCircuit($0) }
        if let i = looper.midiIn.input, !names.contains(i) { names.append(i) }
        let inputs: [String?] = [nil] + names
        return inputs.prefix(8).enumerated().map { MItem(pad: $0.offset, input: .some($0.element), channel: nil) }
            + [MItem(pad: 8, input: nil, channel: 0)] + (1...16).map { MItem(pad: 15 + $0, input: nil, channel: $0) }
    }
    func picked(_ it: MItem) -> Bool {
        if let input = it.input { return looper.midiIn.input == input }
        return looper.midiIn.channel == it.channel
    }
    func pick(_ it: MItem) {
        var m = looper.midiIn
        if let input = it.input { m.input = input } else if let c = it.channel { m.channel = c }
        looper.midiIn = m
        looper.releaseAll(prefix: "midi:")                 // no stuck notes
        objectWillChange.send()
    }

    // ---- Monitor ----
    static let buttons = ["Synth 1", "Synth 2", "MIDI 1", "MIDI 2", "Drum 1", "Drum 2", "Drum 3", "Drum 4", "Preset", "Note",
                          "Velocity", "Gate", "Pattern Settings", "Patterns", "Mixer", "FX", "Record", "Play", "Scales", "Octave ▼",
                          "Octave ▲", "1-16/17-32", "Tempo/Swing", "Clear", "Duplicate", "Save", "Projects", "Shift"]
    private func log(_ m: [UInt8], _ port: String) {
        guard let s = m.first, s != 0xF0 || m.count < 12 else { return }
        if Circuit.isCircuit(port) && m.count >= 3 && m[0] == 0xBE && m[1] == 100 { return }   // the firmware's health report
        monitor.insert((Self.decode(m, port), port, looper.whyIgnored(port, s)), at: 0)
        if monitor.count > 200 { monitor.removeLast(monitor.count - 200) }
    }
    static func decode(_ m: [UInt8], _ port: String) -> String {
        guard m.count >= 2 else { return m.map { String(format: "%02X", $0) }.joined(separator: " ") }
        let s = m[0], a = Int(m[1]), b = m.count > 2 ? Int(m[2]) : 0, type = s & 0xF0, ch = Int(s & 0x0F) + 1
        if Circuit.isCircuit(port) && ch == 15 {
            if type == 0x90 { return "Pad \(a + 1) down" }
            if type == 0x80 { return "Pad \(a + 1) up" }
            if type == 0xB0 && a >= 20 && a < 20 + buttons.count { return "\(buttons[a - 20]) \(b > 0 ? "down" : "up")" }
            if type == 0xB0 && a >= 1 && a <= 8 { return "Knob \(a) \(b >= 64 ? "\(b - 128)" : "+\(b)")" }
            if type == 0xB0 && a == 9 { return "Filter knob \(b)" }
            if type == 0xB0 && a == 10 { return "Volume knob \(b)" }
        }
        switch type {
        case 0x80: return "\(noteName(a)) off"
        case 0x90: return b > 0 ? "\(noteName(a)) on · \(b)" : "\(noteName(a)) off"
        case 0xA0: return "Aftertouch \(noteName(a)) \(b)"
        case 0xB0: return a == 64 ? "Sustain \(b >= 64 ? "down" : "up")" : "CC \(a) = \(b)"
        case 0xC0: return "Program \(a + 1)"
        case 0xD0: return "Pressure \(a)"
        case 0xE0: return "Pitch bend \(((b << 7) | a) - 8192)"
        default: return m.map { String(format: "%02X", $0) }.joined(separator: " ")
        }
    }

    // ---- Folder ----
    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Use This Folder"
        p.directoryURL = looper.session.folder
        if p.runModal() == .OK, let url = p.url {
            looper.session.setFolder(url)
            looper.showToast("Projects folder · \(url.lastPathComponent)")
            objectWillChange.send()
        }
    }

    // ---- the controls, for every page ----
    /// The sound lists' cards (pages 1-4), nil on the other pages.
    var cards: Cards? {
        switch page {
        case 1: looper.instrumentCards
        case 2: looper.kitCards
        case 3: looper.audioCards
        case 4: looper.midiCards
        default: nil
        }
    }

    var count: Int {
        switch page {
        case Self.templates: templateRows.count
        case Self.midiIn: midiItems.count
        default: 1
        }
    }
    func move(_ d: Int) { sel = max(0, min(count - 1, sel + d)); confirmDelete = nil }
    func enter() {
        switch page {
        case Self.templates: makeDefault(sel)
        case Self.midiIn: if sel < midiItems.count { pick(midiItems[sel]) }
        case Self.folder: chooseFolder()
        default: break
        }
    }
    func del() {
        switch page {
        case Self.templates: removeTemplate(sel)
        case Self.monitorPage: monitor.removeAll()
        default: break
        }
    }
    var canDelete: Bool { page == Self.templates ? templateRows[safe: sel]?.name != nil : page == Self.monitorPage && !monitor.isEmpty }

    func padLights() -> [(on: Bool, current: Bool, code: Int)?] {
        if let cards { return cards.padLights() }
        switch page {
        case Self.templates: return templateRows.prefix(32).enumerated().map { (true, $0.offset == sel, isDefault($0.element) ? 0x2B : 0x02) }
        case Self.midiIn:
            var out = [(on: Bool, current: Bool, code: Int)?](repeating: nil, count: 32)
            for (i, it) in midiItems.enumerated() { out[it.pad] = (true, i == sel, picked(it) ? 0x2B : 0x02) }
            return out
        default: return []
        }
    }
    func padDown(_ p: Int) {
        if let cards { cards.padDown(p); looper.objectWillChange.send(); return }
        switch page {
        case Self.templates: if p < templateRows.count { if sel != p { confirmDelete = nil }; sel = p }
        case Self.midiIn: if let i = midiItems.firstIndex(where: { $0.pad == p }) { sel = i; pick(midiItems[i]) }
        default: break
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}

final class SettingsPads: PadPage {
    unowned let model: SettingsModel
    init(_ m: SettingsModel) { model = m }
    func padLights() -> [(on: Bool, current: Bool, code: Int)?] { model.padLights() }
    func padDown(_ pad: Int) { model.padDown(pad) }
    func padUp(_ pad: Int) {}
}

struct SettingsPage: View {
    @EnvironmentObject var looper: Looper
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(Array(SettingsModel.pages.enumerated()), id: \.offset) { i, name in
                    Button { looper.settingsPage = i; model.sel = 0; model.confirmDelete = nil } label: {
                        Text(name).font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.c(i == model.page ? Theme.text : Theme.muted))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6).fill(i == model.page ? mix(Theme.slate, 25, Theme.panel2) : Theme.c(Theme.panel2)))
                    }.buttonStyle(.plain)
                }
            }
            if let cards = model.cards { CardsView(cards: cards) }
            else {
                switch model.page {
                case SettingsModel.templates: templates
                case SettingsModel.midiIn: midi
                case SettingsModel.monitorPage: monitor
                default: folder
                }
            }
        }
    }

    private func row<C: View>(_ i: Int, @ViewBuilder _ content: () -> C) -> some View {
        content()
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(i == model.sel ? mix(Theme.slate, 22, Theme.panel2) : Theme.c(Theme.panel2)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.c(i == model.sel ? Theme.slate : Theme.line)))
            .contentShape(Rectangle())
            .onTapGesture { if model.sel != i { model.confirmDelete = nil }; model.sel = i }
    }

    private var templates: some View {
        Scroll {
            VStack(spacing: 6) {
                ForEach(Array(model.templateRows.enumerated()), id: \.offset) { i, r in
                    row(i) {
                        HStack(spacing: 12) {
                            Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(Theme.c(model.isDefault(r) ? Theme.accent : "#2a2f39"))
                            Text(r.label).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.c(Theme.text))
                            Spacer()
                            HStack(spacing: 3) { ForEach(Array(r.colors.enumerated()), id: \.offset) { RoundedRectangle(cornerRadius: 2).fill(Theme.c($0.element)).frame(width: 7, height: 12) } }
                            Text("\(r.tempo) BPM").font(.mono(11)).foregroundStyle(Theme.c(Theme.muted))
                            Text(r.when).font(.system(size: 11)).foregroundStyle(Theme.c(Theme.muted)).frame(width: 80, alignment: .trailing)
                            Button(model.isDefault(r) ? "Default" : "Make default") { model.sel = i; model.makeDefault(i) }
                            if r.name != nil {
                                Button(model.confirmDelete == r.name ? "Delete?" : "Delete") { model.sel = i; model.removeTemplate(i) }
                            }
                        }
                    }
                }
            }
        }
    }

    private var midi: some View {
        let items = model.midiItems
        return GeometryReader { g in
            let w = (g.size.width - 7 * PanelView.gap) / 8, h = (g.size.height - 3 * PanelView.gap) / 4
            ZStack(alignment: .topLeading) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                    let label = it.input.map { $0 ?? "All inputs" } ?? (it.channel == 0 ? "Omni" : "\(it.channel!)")
                    Button { model.sel = i; model.pick(it) } label: {
                        Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.c(model.picked(it) ? Theme.text : Theme.muted))
                            .multilineTextAlignment(.center).padding(6)
                            .frame(width: w, height: h)
                            .background(RoundedRectangle(cornerRadius: 8).fill(model.picked(it) ? mix(Theme.accent, 28, Theme.panel2) : Theme.c(Theme.panel2)))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.c(i == model.sel ? Theme.text : Theme.line), lineWidth: i == model.sel ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .offset(x: CGFloat(it.pad & 7) * (w + PanelView.gap), y: CGFloat(it.pad >> 3) * (h + PanelView.gap))
                }
            }
        }
    }

    private var monitor: some View {
        Scroll {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(model.monitor.enumerated()), id: \.offset) { _, m in
                    HStack(spacing: 12) {
                        Text(m.text).font(.mono(12)).foregroundStyle(Theme.c(m.why == nil || Circuit.isCircuit(m.port) ? Theme.text : Theme.muted))
                        Spacer()
                        if let why = m.why, !Circuit.isCircuit(m.port) { Text(why).font(.system(size: 11)).foregroundStyle(Theme.c(Theme.muted)) }
                        Text(m.port).font(.system(size: 11)).foregroundStyle(Theme.c(Theme.muted)).lineLimit(1)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 3)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.c(Theme.bg)))
    }

    private var folder: some View {
        VStack(alignment: .leading, spacing: 12) {
            row(0) {
                HStack {
                    Image(systemName: "folder").foregroundStyle(Theme.c(Theme.muted))
                    Text(looper.session.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.mono(13)).foregroundStyle(Theme.c(Theme.text))
                    Spacer()
                    Button("Choose…") { model.chooseFolder() }
                }
            }
            Spacer()
        }
    }
}

extension Looper {
    var settingsModel: SettingsModel {
        if let m = settingsModelStore { return m }
        let m = SettingsModel(looper: self)
        settingsModelStore = m
        return m
    }
    var settingsCards: PadPage { SettingsPads(settingsModel) }
}
