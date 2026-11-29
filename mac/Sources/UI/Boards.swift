import SwiftUI

/// A board: eight columns, one per Circuit pad column, each a main knob, three controls and an
/// on/off switch, plus 32 presets that lie on the pads while Shift is held. The FX pedalboard is
/// one; every plugin (built-in instrument) is one, which is what gives it its direct hardware
/// mapping: the column's knob turns its main control, hold pad 1, 2 or 3 of the column and turn it
/// for that control instead, the bottom pad is the switch (synthpage.js, fxpage.js).
protocol Board: AnyObject {
    var title: String { get }
    var presetName: String { get }
    var presetRows: [PresetRow] { get }
    var held: [Int?] { get set }                    // per column: the control row held on the Circuit
    func columnName(_ col: Int) -> String
    func columnColor(_ col: Int) -> String
    func columnCode(_ col: Int) -> Int              // the Circuit's light colour
    func columnIcon(_ col: Int) -> String?          // an oscillator's waveform
    func param(_ col: Int, _ row: Int?) -> KnobParam
    func get(_ col: Int, _ row: Int?) -> Double
    func set(_ col: Int, _ row: Int?, _ v: Double)
    func isOn(_ col: Int) -> Bool
    func toggle(_ col: Int)
    func preset(_ i: Int)
    func isCurrent(_ i: Int) -> Bool
}

extension Board {
    /// A relative turn (the Circuit's knobs, scrolling). Stepped controls move a step per few clicks.
    func nudge(_ col: Int, _ delta: Double, row: Int?? = nil, acc: inout [String: Double]) {
        let r = row ?? held[col]
        let spec = param(col, r)
        if spec.steps > 0 {
            let k = "\(col):\(r.map(String.init) ?? "m")"
            acc[k, default: 0] += delta
            if abs(acc[k]!) < 3 { return }
            let dir = acc[k]! > 0 ? 1.0 : -1.0
            acc[k] = 0
            return set(col, r, get(col, r) + dir / Double(spec.steps - 1))
        }
        set(col, r, get(col, r) + delta * 0.01)
    }

    /// Snap a value to a stepped control's stops.
    func snapped(_ col: Int, _ row: Int?, _ v: Double) -> Double {
        let c = max(0, min(1, v)), spec = param(col, row)
        return spec.steps > 0 ? (c * Double(spec.steps - 1)).rounded() / Double(spec.steps - 1) : c
    }

    /// Per column, the value its knob turns right now (the Circuit's knob lights).
    var values: [Double] { (0..<8).map { get($0, held[$0]) } }
    var codes: [Int] { (0..<8).map { columnCode($0) } }

    // The Circuit's pads: rows 1-3 pick a control while held, row 4 is the switch; with Shift, presets.
    func padPress(_ pad: Int, shift: Bool) {
        if shift { if pad < 32 { preset(pad) }; return }
        let row = pad >> 3, col = pad & 7
        if row == 3 { toggle(col) } else { held[col] = row }
    }
    func padRelease(_ pad: Int) {
        let row = pad >> 3, col = pad & 7
        if row < 3 && held[col] == row { held[col] = nil }
    }
    /// The pads' lights: on, current (white), colour code.
    func padState(shift: Bool) -> [(on: Bool, current: Bool, code: Int)] {
        if shift {
            var out: [(on: Bool, current: Bool, code: Int)] = []
            for (r, row) in presetRows.enumerated() { for c in row.presets.indices { out.append((true, isCurrent(r * 8 + c), row.code)) } }
            return out
        }
        var out: [(on: Bool, current: Bool, code: Int)] = []
        for row in 0..<4 {
            for col in 0..<8 {
                let h: Int? = held[col]
                out.append((isOn(col), row < 3 && h == row, columnCode(col)))
            }
        }
        return out
    }
}

// ---- the synth (plugin #1) ---------------------------------------------------------------------------

final class SynthBoard: Board {
    unowned let looper: Looper
    var held: [Int?] = Array(repeating: nil, count: 8)
    init(looper: Looper) { self.looper = looper }

    private var t: Int { looper.engine.selected }
    private var s: SynthSettings { looper.audio.synth[t] }
    private var cols: [SynthColDef] { Presets.shared.synth.cols }
    private func edit(_ f: (inout SynthSettings) -> Void) {
        var x = s
        f(&x)
        x.edited = true
        looper.setSynth(t, x)
    }

    var title: String { "Track \(t + 1) · Synth" }
    var presetName: String { s.preset + (s.edited ? " (edited)" : "") }
    var presetRows: [PresetRow] { Presets.shared.synth.presetRows }
    func columnName(_ col: Int) -> String { cols[col].name }
    func columnColor(_ col: Int) -> String { Presets.shared.synth.sections[cols[col].section]?.color ?? Theme.text }
    func columnCode(_ col: Int) -> Int { Presets.shared.synth.sections[cols[col].section]?.code ?? 0 }
    func columnIcon(_ col: Int) -> String? { ["saw", "square", "sine", "noise"].contains(cols[col].id) ? cols[col].id : nil }
    func param(_ col: Int, _ row: Int?) -> KnobParam { row.map { cols[col].params[$0] } ?? cols[col].main }
    func get(_ col: Int, _ row: Int?) -> Double {
        guard let c = s.cols[cols[col].id] else { return 0 }
        return row.map { c.p[$0] } ?? c.main
    }
    /// Turning a control switches its column on.
    func set(_ col: Int, _ row: Int?, _ v: Double) {
        let x = snapped(col, row, v)
        if get(col, row) == x { return }
        edit { st in
            guard var c = st.cols[cols[col].id] else { return }
            if let row { c.p[row] = x } else { c.main = x }
            c.on = true
            st.cols[cols[col].id] = c
        }
    }
    func isOn(_ col: Int) -> Bool { s.cols[cols[col].id]?.on ?? false }
    func toggle(_ col: Int) { edit { $0.cols[cols[col].id]?.on.toggle() } }
    func preset(_ i: Int) { looper.setSynth(t, Presets.shared.synthPreset(i)) }
    func isCurrent(_ i: Int) -> Bool { Presets.shared.synth.presets[i].preset == s.preset && !s.edited }

    // The voice settings in the page's header.
    func setMode(_ m: String) { edit { $0.mode = m } }
    func voice(_ id: String) -> Double {
        switch id { case "glide": s.glide; case "velocity": s.velocity; default: s.volume }
    }
    func setVoice(_ id: String, _ v: Double) {
        let c = max(0, min(1, v))
        edit { st in
            switch id { case "glide": st.glide = c; case "velocity": st.velocity = c; default: st.volume = c }
        }
    }
}

// ---- the FX pedalboard -----------------------------------------------------------------------------------

final class FxBoard: Board {
    unowned let looper: Looper
    var held: [Int?] = Array(repeating: nil, count: 8)
    init(looper: Looper) { self.looper = looper }

    private var t: Int { looper.engine.selected }
    private var s: FxSettings { looper.audio.fx[t] }
    private var pedals: [PedalDef] { Presets.shared.fx.pedals }
    private func edit(_ f: (inout FxSettings) -> Void) {
        var x = s
        f(&x)
        x.edited = true
        looper.setFx(t, x)
    }

    var title: String { "Track \(t + 1) · \(looper.nameOf(t))" }
    var presetName: String { s.preset + (s.edited ? " (edited)" : "") }
    var presetRows: [PresetRow] { Presets.shared.fx.presetRows }
    var bypassed: Bool { !s.on }
    func columnName(_ col: Int) -> String { pedals[col].name }
    func columnColor(_ col: Int) -> String { pedals[col].color }
    func columnCode(_ col: Int) -> Int { pedals[col].code }
    func columnIcon(_ col: Int) -> String? { nil }
    func param(_ col: Int, _ row: Int?) -> KnobParam {
        row.map { pedals[col].params[$0] } ?? KnobParam(name: "Mix", steps: 0, labels: Presets.shared.fx.mixLabels)
    }
    func get(_ col: Int, _ row: Int?) -> Double {
        guard let p = s.pedals[pedals[col].id] else { return 0 }
        return row.map { p.p[$0] } ?? p.mix
    }
    func set(_ col: Int, _ row: Int?, _ v: Double) {
        let x = snapped(col, row, v)
        if get(col, row) == x { return }
        edit { st in
            guard var p = st.pedals[pedals[col].id] else { return }
            if let row { p.p[row] = x } else { p.mix = x }
            p.on = true
            st.pedals[pedals[col].id] = p
        }
    }
    func isOn(_ col: Int) -> Bool { s.on && (s.pedals[pedals[col].id]?.on ?? false) }
    func toggle(_ col: Int) { edit { $0.pedals[pedals[col].id]?.on.toggle() } }
    func preset(_ i: Int) {
        var p = Presets.shared.fxPreset(i)
        p.on = s.on
        looper.setFx(t, p)
    }
    func isCurrent(_ i: Int) -> Bool { Presets.shared.fx.presets[i].preset == s.preset && !s.edited }
    /// Bypass the selected (or another) track's FX.
    func bypass(_ track: Int? = nil) {
        let tr = track ?? t
        var x = looper.audio.fx[tr]
        x.on.toggle()
        looper.setFx(tr, x)
    }
}

// ---- the page ---------------------------------------------------------------------------------------

/// A board on screen: its header, then its eight columns, or with Shift held its 32 presets.
struct BoardPage<Header: View>: View {
    @EnvironmentObject var looper: Looper
    let board: Board
    var sections: [(name: String, color: String, span: Int)] = []
    @ViewBuilder var header: () -> Header
    @State private var acc: [String: Double] = [:]

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Text(board.title).font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.c(Theme.text))
                Text(board.presetName).font(.system(size: 13)).foregroundStyle(Theme.c(Theme.muted))
                Spacer()
                header()
            }
            .frame(height: 30)
            if !sections.isEmpty && !looper.shiftDown {
                GeometryReader { g in
                    let colW = (g.size.width - 7 * PanelView.gap) / 8
                    HStack(spacing: PanelView.gap) {
                        ForEach(Array(sections.enumerated()), id: \.offset) { _, s in
                            VStack(spacing: 3) {
                                Text(s.name.uppercased()).font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(Theme.c(s.color))
                                Rectangle().fill(Theme.c(s.color)).frame(height: 2)
                            }
                            .frame(width: CGFloat(s.span) * colW + CGFloat(s.span - 1) * PanelView.gap)
                        }
                    }
                }
                .frame(height: 18)
            }
            if looper.shiftDown { presets } else { columns }
        }
    }

    private var columns: some View {
        HStack(spacing: PanelView.gap) {
            ForEach(0..<8, id: \.self) { col in column(col) }
        }
    }

    private func column(_ col: Int) -> some View {
        let color = board.columnColor(col), on = board.isOn(col)
        return VStack(spacing: 6) {
            HStack(spacing: 5) {
                if let icon = board.columnIcon(col) { Wave(kind: icon).stroke(Theme.c(color), lineWidth: 1.5).frame(width: 16, height: 10) }
                Text(board.columnName(col).uppercased()).font(.system(size: 12, weight: .heavy)).tracking(0.6).foregroundStyle(Theme.c(color))
            }
            .padding(.top, 8)
            knob(col, nil, big: true)
            ForEach(0..<3, id: \.self) { row in knob(col, row, big: false) }
            Spacer(minLength: 0)
            Circle().fill(on ? Theme.c(Theme.rec) : Theme.c("#3a1c1c")).frame(width: 7, height: 7)
                .shadow(color: on ? Theme.c(Theme.rec) : .clear, radius: 4)
            Button { board.toggle(col) } label: {
                Circle().fill(RadialGradient(colors: [Theme.c("#596070"), Theme.c("#2a2f39")], center: .topLeading, startRadius: 2, endRadius: 30))
                    .overlay(Circle().strokeBorder(Theme.c("#15181e"), lineWidth: 2))
                    .frame(width: 34, height: 34)
            }.buttonStyle(.plain).padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 9).fill(mix(color, on ? 14 : 6, Theme.panel2)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(mix(color, on ? 60 : 25, Theme.line)))
    }

    private func knob(_ col: Int, _ row: Int?, big: Bool) -> some View {
        let spec = board.param(col, row), v = board.get(col, row)
        let heldHere = row != nil && board.held[col] == row
        return VStack(spacing: 1) {
            Knob(value: v, color: board.columnColor(col), size: big ? 44 : 30, dflt: v, dim: !board.isOn(col),
                 set: { board.set(col, row, $0) })
            Text(spec.name.uppercased()).font(.system(size: 9)).tracking(0.4).foregroundStyle(Theme.c(heldHere ? Theme.text : Theme.muted)).lineLimit(1)
            Text(spec.label(v)).font(.mono(10, .semibold)).foregroundStyle(Theme.c(Theme.text)).lineLimit(1)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 6).fill(heldHere ? Theme.c(board.columnColor(col)).opacity(0.25) : .clear))
    }

    private var presets: some View {
        VStack(spacing: PanelView.gap) {
            ForEach(Array(board.presetRows.enumerated()), id: \.offset) { r, row in
                HStack(spacing: PanelView.gap) {
                    ForEach(Array(row.presets.enumerated()), id: \.offset) { c, name in
                        let i = r * 8 + c, cur = board.isCurrent(i)
                        Button { board.preset(i); looper.shiftLatch = false } label: {
                            ZStack(alignment: .topLeading) {
                                Text("\(i + 1)").font(.mono(10)).foregroundStyle(Theme.c(Theme.muted)).padding(6)
                                VStack(alignment: .leading, spacing: 2) {
                                    if c == 0 { Text(row.kind.uppercased()).font(.system(size: 9, weight: .bold)).tracking(0.8).foregroundStyle(Theme.c(row.color)) }
                                    Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.c(Theme.text)).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(8)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(RoundedRectangle(cornerRadius: 9).fill(mix(row.color, cur ? 40 : 14, Theme.panel2)))
                            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(cur ? Theme.c(Theme.text) : mix(row.color, 45, Theme.line), lineWidth: cur ? 2 : 1))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// An oscillator's waveform, next to its name (synthpage.js WAVE), in a 16 x 10 box.
struct Wave: Shape {
    let kind: String
    func path(in r: CGRect) -> Path {
        let sx = r.width / 16, sy = r.height / 10
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + x * sx, y: r.minY + y * sy) }
        var path = Path()
        switch kind {
        case "saw":
            path.move(to: p(1, 9)); for q in [(8.0, 1.0), (8, 9), (15, 1), (15, 9)] { path.addLine(to: p(q.0, q.1)) }
        case "square":
            path.move(to: p(1, 9)); for q in [(1.0, 1.0), (5, 1), (5, 9), (9, 9), (9, 1), (13, 1), (13, 9), (15, 9)] { path.addLine(to: p(q.0, q.1)) }
        case "sine":
            path.move(to: p(1, 5))
            for i in 1...28 { let x = 1 + Double(i) * 0.5; path.addLine(to: p(x, 5 - 4 * sin((x - 1) / 10 * 2 * .pi))) }
        default:
            let ys = [5.0, 2, 7, 3, 8, 1, 6, 4, 9, 2, 6, 3, 8, 4, 6]
            path.move(to: p(1, ys[0])); for (i, y) in ys.enumerated().dropFirst() { path.addLine(to: p(Double(i + 1), y)) }
        }
        return path
    }
}

// ---- the two pages ---------------------------------------------------------------------------------------

struct SynthPage: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        let b = looper.synthBoard, s = looper.audio.synth[looper.engine.selected]
        let secs = Presets.shared.synth.sections
        let spans: [(String, String, Int)] = [("osc", "", 4), ("filter", "", 1), ("env", "", 2), ("mod", "", 1)]
        BoardPage(board: b, sections: spans.map { (secs[$0.0]?.name ?? "", secs[$0.0]?.color ?? Theme.text, $0.2) }) {
            HStack(spacing: 0) {
                ForEach(Presets.shared.synth.modes, id: \.self) { m in
                    Button { b.setMode(m) } label: {
                        Text(m.capitalized).font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.c(s.mode == m ? Theme.text : Theme.muted))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6).fill(s.mode == m ? mix(SYNTH_COLOR, 30, Theme.panel2) : .clear))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.c(Theme.bg)))
            ForEach(Presets.shared.synth.voiceKnobs, id: \.id) { k in
                HStack(spacing: 6) {
                    Knob(value: b.voice(k.id), color: SYNTH_COLOR, size: 26, dflt: k.dflt, set: { b.setVoice(k.id, $0) })
                    VStack(alignment: .leading, spacing: 0) {
                        Text(k.name.uppercased()).font(.system(size: 9)).foregroundStyle(Theme.c(Theme.muted))
                        Text(k.labels[Int((b.voice(k.id) * 100).rounded())]).font(.mono(10, .semibold)).foregroundStyle(Theme.c(Theme.text))
                    }
                }
            }
        }
    }
}

struct FxPage: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        let b = looper.fxBoard
        BoardPage(board: b) {
            Button { b.bypass() } label: {
                Text(b.bypassed ? "Bypassed" : "FX on").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.c(b.bypassed ? Theme.muted : Theme.text))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(b.bypassed ? Theme.c(Theme.panel2) : mix("#a58af5", 30, Theme.panel2)))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.c(b.bypassed ? Theme.line : "#a58af5")))
            }.buttonStyle(.plain)
        }
    }
}
