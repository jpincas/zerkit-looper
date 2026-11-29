import SwiftUI

/// A page of square cards laid out like the Circuit's pads: up to 16 (the grooves: 32), on the top
/// pad rows, lined up with the track columns, so each card has a pad on the Circuit too (cards.js).
/// Tapping a card (or its pad) switches it in or out of its button's cycle; ✎ edits it.
final class Cards: PadPage {
    struct Item { let key: String; let name: String; let color: String; let code: Int }

    var items: () -> [Item] = { [] }
    var isOn: (String) -> Bool = { _ in true }
    var current: (String) -> Bool = { _ in false }
    var toggle: (String) -> Void = { _ in }
    var usedBy: (String) -> String = { _ in "" }
    var onEdit: ((String) -> Void)?
    var onNew: (() -> Void)?
    var newLabel = ""
    var max = 16

    func padLights() -> [(on: Bool, current: Bool, code: Int)?] {
        items().prefix(max).map { (isOn($0.key), current($0.key), $0.code) }
    }
    func padDown(_ pad: Int) {
        let list = items()
        if pad < min(max, list.count) { toggle(list[pad].key) }
    }
    func padUp(_ pad: Int) {}
}

/// "Tracks 1, 3" for a card.
func tracksUsing(_ instruments: [String], _ key: String) -> String {
    let t = instruments.enumerated().filter { $0.element == key }.map { "\($0.offset + 1)" }
    return t.isEmpty ? "" : "Track\(t.count > 1 ? "s" : "") \(t.joined(separator: ", "))"
}

struct CardsView: View {
    @EnvironmentObject var looper: Looper
    let cards: Cards

    var body: some View {
        let list = Array(cards.items().prefix(cards.max))
        GeometryReader { g in
            let sq = (g.size.width - 7 * PanelView.gap) / 8
            VStack(alignment: .leading, spacing: PanelView.gap) {
                ForEach(0..<Int((Double(cards.max) / 8).rounded(.up)), id: \.self) { row in
                    HStack(spacing: PanelView.gap) {
                        ForEach(0..<8, id: \.self) { col in
                            let i = row * 8 + col
                            if i < list.count { card(list[i], i).frame(width: sq, height: sq) }
                            else { Color.clear.frame(width: sq, height: sq) }
                        }
                    }
                }
                if let onNew = cards.onNew {
                    Button(action: onNew) {
                        Text("＋ \(cards.newLabel)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.c(Theme.text))
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.c(Theme.panel2)))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.c(Theme.line)))
                    }.buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func card(_ item: Cards.Item, _ i: Int) -> some View {
        let on = cards.isOn(item.key), cur = cards.current(item.key)
        return Button { cards.toggle(item.key); looper.objectWillChange.send() } label: {
            ZStack(alignment: .topLeading) {
                Text("\(i + 1)").font(.mono(11)).foregroundStyle(Theme.c(Theme.muted)).padding(8)
                Circle().fill(on ? Theme.c(item.color) : Theme.c("#2a2f39")).frame(width: 8, height: 8)
                    .shadow(color: on ? Theme.c(item.color) : .clear, radius: 3)
                    .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 10).padding(.top, 10)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.c(on ? Theme.text : Theme.muted)).lineLimit(2)
                    Text(cards.usedBy(item.key)).font(.system(size: 10)).foregroundStyle(Theme.c(Theme.muted)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(8)
                if let edit = cards.onEdit {
                    Button { edit(item.key) } label: {
                        Image(systemName: "pencil").font(.system(size: 11)).foregroundStyle(Theme.c(Theme.muted))
                            .frame(width: 22, height: 22).background(Circle().fill(Theme.c(Theme.panel2)))
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(6)
                }
            }
            .background(RoundedRectangle(cornerRadius: 9).fill(mix(item.color, cur ? 32 : on ? 14 : 4, Theme.panel2)))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(cur ? Theme.c(Theme.text) : mix(item.color, on ? 45 : 15, Theme.line), lineWidth: cur ? 2 : 1))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

// ---- the pages' cards -------------------------------------------------------------------------------

extension Looper {
    private func cardsFor(_ id: String, make: (Cards) -> Void) -> Cards {
        if let c = cardCache[id] { return c }
        let c = Cards()
        make(c)
        cardCache[id] = c
        return c
    }

    /// Settings › Instruments: the sampled instruments (tap: in or out of Instrument's steps).
    var instrumentCards: Cards {
        cardsFor("presets") { c in
            c.items = { [unowned self] in registry.all.filter { $0.kind == .sampled }.map { .init(key: $0.key, name: $0.name, color: $0.color, code: $0.code) } }
            c.isOn = { [unowned self] in presetOn[$0] == true }
            c.current = { [unowned self] in audio.instruments[engine.selected] == $0 }
            c.toggle = { [unowned self] in presetOn[$0] = !(presetOn[$0] ?? false) }
            c.usedBy = { [unowned self] k in let u = tracksUsing(audio.instruments, k); return u.isEmpty ? (registry[k]?.builtIn == true ? "built-in" : "yours") : u }
            c.onEdit = { [unowned self] k in
                if registry[k]?.builtIn == true { showToast("Built-in instruments can't be edited", warn: true) } else { editor = .instrument(InstrumentDraft(looper: self, key: k)) }
            }
            c.onNew = { [unowned self] in editor = .instrument(InstrumentDraft(looper: self, key: nil)) }
            c.newLabel = "New instrument"
        }
    }

    /// Settings › Kits: every kit (tap: in or out of Kits' steps).
    var kitCards: Cards {
        cardsFor("kits") { c in
            c.items = { [unowned self] in registry.all.filter { $0.kind == .kit }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
                .map { .init(key: $0.key, name: $0.name, color: $0.color, code: $0.code) } }
            c.isOn = { [unowned self] in kitOn[$0] != false }
            c.current = { [unowned self] in audio.instruments[engine.selected] == $0 }
            c.toggle = { [unowned self] in kitOn[$0] = kitOn[$0] == false }
            c.usedBy = { [unowned self] k in let u = tracksUsing(audio.instruments, k); return u.isEmpty ? (registry[k]?.builtIn == true ? "built-in" : "") : u }
            c.onEdit = { [unowned self] k in editor = .kit(KitDraft(looper: self, key: k)) }
            c.onNew = { [unowned self] in editor = .kit(KitDraft(looper: self, key: nil)) }
            c.newLabel = "New kit"
        }
    }

    /// A kit's page: its grooves (tap: on the selected track).
    var grooveCards: Cards {
        cardsFor("grooves") { c in
            c.items = { [unowned self] in
                // Each set (a groove and its variations) in its own colour, four colours round.
                var sets: [Int] = []
                return Groove.forKit(inst(engine.selected).name).map { i in
                    let g = Groove.all[i]
                    if sets.last != g.set { sets.append(g.set) }
                    let c = (sets.count - 1) % 4
                    return .init(key: String(i), name: g.name, color: Groove.kindColors[c], code: Groove.kindCodes[c])
                }
            }
            c.current = { [unowned self] in engine.tracks[engine.selected].groove == Groove.all[Int($0)!].name }
            c.toggle = { [unowned self] in groove(Groove.all[Int($0)!]) }
            c.usedBy = { let g = Groove.all[Int($0)!]; return "\(Int(g.bpm))\(g.swing > 50 ? " · \(Int(g.swing))%" : "")" }
            c.max = 32
        }
    }

    /// Settings › Audio: audio instruments (an audio input each).
    var audioCards: Cards {
        cardsFor("audio") { c in
            c.items = { [unowned self] in registry.all.filter { $0.kind == .audio }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
                .map { .init(key: $0.key, name: $0.name, color: $0.color, code: $0.code) } }
            c.isOn = { [unowned self] in audioOn[$0] != false }
            c.current = { [unowned self] in audio.instruments[engine.selected] == $0 }
            c.toggle = { [unowned self] in audioOn[$0] = audioOn[$0] == false }
            c.usedBy = { [unowned self] k in
                let d = registry[k]
                let state = d?.input == nil ? "no input" : !AudioInputs.names().contains(d!.input!) ? "not connected" : ""
                return [tracksUsing(audio.instruments, k), state].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            c.onEdit = { [unowned self] k in editor = .audio(AudioDraft(looper: self, key: k)) }
            c.onNew = { [unowned self] in editor = .audio(AudioDraft(looper: self, key: nil)) }
            c.newLabel = "New audio"
        }
    }

    /// Settings › MIDI: MIDI instruments (an output and channel each).
    var midiCards: Cards {
        cardsFor("midi") { c in
            c.items = { [unowned self] in registry.all.filter { $0.kind == .midi }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
                .map { .init(key: $0.key, name: $0.name, color: $0.color, code: $0.code) } }
            c.isOn = { [unowned self] in midiOn[$0] != false }
            c.current = { [unowned self] in audio.instruments[engine.selected] == $0 }
            c.toggle = { [unowned self] in midiOn[$0] = midiOn[$0] == false }
            c.usedBy = { [unowned self] k in
                let d = registry[k]
                let state = d?.output == nil ? "no output" : midi?.destination(d!.output!) == nil ? "not connected" : "ch \(d!.channel)"
                return [tracksUsing(audio.instruments, k), state].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            c.onEdit = { [unowned self] k in editor = .midi(MidiDraft(looper: self, key: k)) }
            c.onNew = { [unowned self] in editor = .midi(MidiDraft(looper: self, key: nil)) }
            c.newLabel = "New MIDI instrument"
        }
    }
}
