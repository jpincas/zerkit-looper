import SwiftUI

/// The playing panel under the looper (Play / Note): a two-octave keyboard on instrument and MIDI
/// tracks, the 16-pad kit on drum tracks. The computer keyboard plays its first octave.
struct KeysArea: View {
    static let height: CGFloat = 150
    @EnvironmentObject var looper: Looper
    var body: some View {
        let l = looper, sel = l.engine.selected, d = l.inst(sel)
        HStack(spacing: PanelView.gap) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Track \(sel + 1)").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.c(Theme.text))
                Text(l.nameOf(sel)).font(.system(size: 12)).foregroundStyle(Theme.c(d.color)).lineLimit(1)
                if !d.isDrums && d.kind != .audio {
                    Text("C\(l.octaves[sel])–B\(l.octaves[sel] + 1)").font(.system(size: 12)).foregroundStyle(Theme.c(Theme.muted))
                }
            }
            .frame(width: PanelView.side, alignment: .leading)
            Group {
                if d.isDrums { KitPads() }
                else if d.kind == .audio { Color.clear }
                else { Keyboard() }
            }
            .frame(maxWidth: .infinity)
            Color.clear.frame(width: PanelView.side)
        }
        .padding(.horizontal, 16).padding(.bottom, 16).padding(.top, 14)
        .frame(height: KeysArea.height)
        .overlay(alignment: .top) { Rectangle().fill(Theme.c(Theme.line)).frame(height: 1) }
    }
}

/// Presses on a key or pad: down plays, up lets go (a key held while dragging stays the same key).
struct Playable: ViewModifier {
    @EnvironmentObject var looper: Looper
    let id: String
    let s: Int
    @State private var down = false
    func body(content: Content) -> some View {
        content.gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in if !down { down = true; looper.press("ptr\(id)", s) } }
            .onEnded { _ in down = false; looper.release("ptr\(id)") })
    }
}

struct Keyboard: View {
    @EnvironmentObject var looper: Looper
    static let letters = ["A", "W", "S", "E", "D", "F", "T", "G", "Y", "H", "U", "J"]
    var body: some View {
        let l = looper, sel = l.engine.selected, color = l.inst(sel).color
        let down = Set(l.heldNotes(sel).map { l.keyFor(sel, $0) })
        let loop = Set(l.engine.loopSounding(sel).map { l.keyFor(sel, $0) })
        GeometryReader { g in
            let ww = g.size.width / 14, bw = ww * 0.62
            ZStack(alignment: .topLeading) {
                ForEach(Array(whites.enumerated()), id: \.offset) { i, s in
                    key(s, white: true, down: down.contains(s), loop: loop.contains(s), color: color)
                        .frame(width: ww - 2, height: g.size.height)
                        .offset(x: CGFloat(i) * ww)
                }
                ForEach(blacks, id: \.self) { s in
                    key(s, white: false, down: down.contains(s), loop: loop.contains(s), color: color)
                        .frame(width: bw, height: g.size.height * 0.6)
                        .offset(x: CGFloat(whitesBefore(s)) * ww - bw / 2 - 1)
                }
            }
        }
    }

    private var whites: [Int] { (0..<24).filter { !isBlack($0 % 12) } }
    private var blacks: [Int] { (0..<24).filter { isBlack($0 % 12) } }
    private func whitesBefore(_ s: Int) -> Int { (0..<s).filter { !isBlack($0 % 12) }.count }

    private func key(_ s: Int, white: Bool, down: Bool, loop: Bool, color: String) -> some View {
        let l = looper, oct = l.octaves[l.engine.selected]
        let base = white ? "#eceef2" : "#1b1e24"
        let fill: Color = down ? Theme.c(color) : loop ? mix(color, white ? 35 : 45, base) : Theme.c(base)
        return RoundedRectangle(cornerRadius: 4).fill(fill)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.c(white ? "#9aa1ad" : "#000"), lineWidth: 0.5))
            .overlay(alignment: .bottom) {
                VStack(spacing: 2) {
                    if s < 12 { Text(Self.letters[s]).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.c(white ? "#20242b" : "#c9ced8")) }
                    if white { Text(s % 12 == 0 ? "C\(oct + s / 12)" : NOTE_NAMES[s % 12]).font(.system(size: 10)).foregroundStyle(Theme.c("#7d8594")) }
                }.padding(.bottom, 6)
            }
            .modifier(Playable(id: "key\(s)", s: s))
    }
}

/// Kit pads: pads 1-8 along the bottom row, 9-16 above (as on the Circuit).
struct KitPads: View {
    @EnvironmentObject var looper: Looper
    var body: some View {
        let l = looper, sel = l.engine.selected, d = l.inst(sel)
        let down = Set(l.heldNotes(sel).map { kitPad($0) })
        let loop = Set(l.engine.loopSounding(sel).map { kitPad($0) })
        VStack(spacing: 8) {
            ForEach([1, 0], id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(0..<8, id: \.self) { c in
                        let i = row * 8 + c
                        let name = i < d.padNames.count ? d.padNames[i] : KIT[i].name
                        let empty = name.isEmpty
                        RoundedRectangle(cornerRadius: 7)
                            .fill(down.contains(i) ? Theme.c(d.color) : loop.contains(i) ? mix(d.color, 40, Theme.pad) : Theme.c(Theme.pad))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.c(Theme.line)))
                            .overlay(alignment: .topLeading) {
                                Text(empty ? "—" : name).font(.system(size: 11)).foregroundStyle(Theme.c(empty ? "#4d5462" : Theme.text)).lineLimit(1).padding(6)
                            }
                            .overlay(alignment: .bottomTrailing) {
                                Text("\(i + 1)").font(.mono(10)).foregroundStyle(Theme.c("#4d5462")).padding(6)
                            }
                            .modifier(Playable(id: "pad\(i)", s: i))
                    }
                }
            }
        }
    }
}
