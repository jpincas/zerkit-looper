import AppKit
import SwiftUI

/// A knob: drag up or down or scroll to turn it, double-click for its default. 270° of travel from
/// the bottom left, the value filled in in its colour (styles.css .dial).
struct Knob: View {
    var value: Double
    var color: String = Theme.text
    var size: CGFloat = 52
    var label: String? = nil
    /// What it turns with Shift held, named beside its label as the buttons do (⇧ and grey).
    var shiftLabel: String? = nil
    var dflt: Double = 0.5
    var dim = false
    /// A second value it turns with Shift held (-1..1), shown as a left-right strip under it.
    var pan: Double? = nil
    var shiftHeld: () -> Bool = { false }
    var set: (Double) -> Void
    var setPan: ((Double) -> Void)? = nil
    var panDflt: Double = 0

    @State private var dragStart: (value: Double, panning: Bool)?

    var body: some View {
        VStack(spacing: 4) {
            dial
                .frame(width: size, height: size)
                .onScrollWheel { dy, shift in
                    if (shift || shiftHeld()), let setPan, let pan { setPan(max(-1, min(1, pan + dy * 0.05))) }
                    else { set(max(0, min(1, value + dy * 0.03))) }
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if dragStart == nil {
                            let panning = setPan != nil && (NSEvent.modifierFlags.contains(.shift) || shiftHeld())
                            dragStart = (panning ? (pan ?? 0) : value, panning)
                        }
                        guard let s = dragStart else { return }
                        let d = -g.translation.height / 150
                        if s.panning { setPan?(max(-1, min(1, s.value + d * 2))) } else { set(max(0, min(1, s.value + d))) }
                    }
                    .onEnded { _ in dragStart = nil })
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    if setPan != nil && (NSEvent.modifierFlags.contains(.shift) || shiftHeld()) { setPan?(panDflt) } else { set(dflt) }
                })
            if let pan {
                PanStrip(value: pan, color: color, lit: shiftHeld()).equatable()
            } else if let label {
                let held = shiftHeld()
                HStack(spacing: 5) {
                    Text(label.uppercased()).font(.system(size: 10)).tracking(0.6)
                        .foregroundStyle(Theme.c(Theme.muted)).opacity(shiftLabel != nil && held ? 0.5 : 1)
                    if let shiftLabel {
                        HStack(spacing: 2) {
                            Image(systemName: "shift").font(.system(size: 8))
                            Text(shiftLabel.uppercased()).tracking(0.6)
                        }
                        .font(.system(size: 9)).foregroundStyle(Theme.c(held ? Theme.text : Theme.muted)).opacity(held ? 1 : 0.6)
                    }
                }.lineLimit(1)
            }
        }
    }

    private var dial: some View { Dial(value: value, color: color, size: size, dim: dim).equatable() }
}

/// A knob's face: redrawn only when its value or look changes.
struct Dial: View, Equatable {
    let value: Double
    let color: String
    let size: CGFloat
    let dim: Bool

    var body: some View {
        Canvas { ctx, sz in
            let r = sz.width / 2, c = CGPoint(x: r, y: r)
            let ring = r * 0.84, w = max(3, r * 0.24)
            func arc(_ from: Double, _ to: Double) -> Path {
                var p = Path()
                p.addArc(center: c, radius: ring, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false)
                return p
            }
            // The track and the value: 270° from the bottom left (135°, screen angles), round ends.
            let round = StrokeStyle(lineWidth: w, lineCap: .round)
            ctx.stroke(arc(135, 405), with: .color(Theme.c("#2e333d")), style: round)
            if value > 0.004 { ctx.stroke(arc(135, 135 + 270 * value), with: .color(Theme.c(color).opacity(dim ? 0.45 : 1)), style: round) }
            // The cap: lit from above, with a fine dark edge.
            let cr = ring - w / 2 - max(2, r * 0.1)
            let cap = Path(ellipseIn: CGRect(x: c.x - cr, y: c.y - cr, width: cr * 2, height: cr * 2))
            ctx.fill(cap, with: .linearGradient(Gradient(colors: [Theme.c("#3a404c"), Theme.c("#23272f")]),
                                                 startPoint: CGPoint(x: c.x, y: c.y - cr), endPoint: CGPoint(x: c.x, y: c.y + cr)))
            ctx.stroke(cap, with: .color(.black.opacity(0.45)), lineWidth: 1)
            // The pointer, on the cap.
            let a = Angle.degrees(135 + 270 * value).radians
            var p = Path()
            p.move(to: CGPoint(x: c.x + cos(a) * cr * 0.3, y: c.y + sin(a) * cr * 0.3))
            p.addLine(to: CGPoint(x: c.x + cos(a) * cr * 0.82, y: c.y + sin(a) * cr * 0.82))
            ctx.stroke(p, with: .color(Theme.c(Theme.text)), style: StrokeStyle(lineWidth: max(2, size / 20), lineCap: .round))
        }
    }
}

/// The left-right position under a track knob: a strip with a centre mark, filled from the centre.
struct PanStrip: View, Equatable {
    let value: Double
    let color: String
    let lit: Bool
    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width, h: CGFloat = 6, y = (sz.height - h) / 2
            ctx.fill(Path(roundedRect: CGRect(x: 0, y: y, width: w, height: h), cornerRadius: 3), with: .color(Theme.c(lit ? "#3a4150" : "#2b303a")))
            if lit { ctx.stroke(Path(roundedRect: CGRect(x: 0.5, y: y + 0.5, width: w - 1, height: h - 1), cornerRadius: 3), with: .color(Theme.c(Theme.slate)), lineWidth: 1) }
            ctx.fill(Path(CGRect(x: w / 2 - 0.5, y: y - 2, width: 1, height: 10)), with: .color(Theme.c("#4d5462")))
            let x0 = w / 2 + min(0, value) * w / 2, fw = abs(value) * w / 2
            ctx.fill(Path(roundedRect: CGRect(x: x0, y: y, width: fw, height: h), cornerRadius: 3), with: .color(mix(color, 65, Theme.body)))
            ctx.fill(Path(roundedRect: CGRect(x: w / 2 + value * w / 2 - 2, y: y - 2, width: 4, height: 10), cornerRadius: 2), with: .color(Theme.c(Theme.text)))
        }
        .frame(width: 46, height: 10)
    }
}

/// A panel button: up to three actions, top to bottom: what Shift does (grey, with ⇧), what holding
/// it does (blue), and what a tap does (the main label), then an optional readout.
struct PanelButton<Extra: View>: View {
    var tap: String
    var shift: String = ""
    var hold: String = ""
    var on = false          // lit: something to do (Save with unsaved changes, Undo with something to undo)
    var pageOn = false      // its page is open
    var tint: String? = nil
    var disabled = false
    var action: () -> Void
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                if !shift.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "shift").font(.system(size: 8))
                        Text(shift)
                    }.font(.system(size: 9)).foregroundStyle(Theme.c(Theme.muted)).lineLimit(1)
                }
                if !hold.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "clock").font(.system(size: 8))
                        Text(hold)
                    }.font(.system(size: 9)).foregroundStyle(Theme.c("#4aa8c4")).lineLimit(1)
                }
                if !tap.isEmpty { Text(tap).font(.system(size: 13)).foregroundStyle(Theme.c(Theme.text)).lineLimit(1) }
                extra()
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 7).fill(background))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(border, lineWidth: pageOn ? 2 : 1))
            .contentShape(Rectangle())
            .opacity(disabled ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private var background: Color {
        if let tint { return mix(tint, 22, Theme.panel2) }
        return pageOn ? mix(Theme.slate, 22, Theme.panel2) : Theme.c(Theme.panel2)
    }
    private var border: Color {
        if let tint { return Theme.c(tint) }
        if pageOn { return Theme.c(Theme.slate) }
        return Theme.c(on ? "#4d5462" : Theme.line)
    }
}

extension PanelButton where Extra == EmptyView {
    init(tap: String, shift: String = "", hold: String = "", on: Bool = false, pageOn: Bool = false, tint: String? = nil,
         disabled: Bool = false, action: @escaping () -> Void) {
        self.init(tap: tap, shift: shift, hold: hold, on: on, pageOn: pageOn, tint: tint, disabled: disabled, action: action, extra: { EmptyView() })
    }
}

/// The tempo readout: an old calculator's orange seven-segment digits behind dark glass.
struct LCD: View, Equatable {
    static func == (a: LCD, b: LCD) -> Bool { a.value == b.value && a.unit == b.unit }
    let value: Int
    let unit: String

    private static let segs: [Character: [CGPoint]] = {
        func pts(_ s: String) -> [CGPoint] {
            s.split(separator: " ").map { pair in
                let xy = pair.split(separator: ",").map { Double($0)! }
                return CGPoint(x: xy[0], y: xy[1])
            }
        }
        return [
            "a": pts("6,3 9,0 31,0 34,3 31,6 9,6"), "b": pts("37,5 40,8 40,30 37,33 34,30 34,8"),
            "c": pts("37,37 40,40 40,62 37,65 34,62 34,40"), "d": pts("6,67 9,64 31,64 34,67 31,70 9,70"),
            "e": pts("3,37 6,40 6,62 3,65 0,62 0,40"), "f": pts("3,5 6,8 6,30 3,33 0,30 0,8"),
            "g": pts("6,35 9,32 31,32 34,35 31,38 9,38"),
        ]
    }()
    private static let digits = ["abcdef", "bc", "abdeg", "abcdg", "bcfg", "acdfg", "acdefg", "abc", "abcdefg", "abcdfg"]

    var body: some View {
        let text = String(String(value).suffix(3)).leftPad(3)
        HStack(alignment: .bottom, spacing: 7) {
            // One canvas for the three digits, with room round them: the slant and the glow reach
            // past each digit's box, and a canvas would cut them off with a hard edge.
            Canvas { ctx, sz in
                let m: CGFloat = 5, s = 33.0 / 71
                for (i, ch) in text.enumerated() {
                    let lit = ch == " " ? "" : Self.digits[Int(String(ch))!]
                    var c = ctx
                    // Slanted like a calculator's: the top leans right.
                    c.transform = CGAffineTransform(a: 1, b: 0, c: -0.12, d: 1, tx: m + CGFloat(i) * 24 + 4, ty: m)
                    for (k, poly) in Self.segs {
                        var p = Path()
                        p.addLines(poly.map { CGPoint(x: $0.x * s, y: $0.y * s) })
                        p.closeSubpath()
                        if lit.contains(k) {
                            c.drawLayer { l in
                                l.addFilter(.shadow(color: Color(hex: "#ff7a10").opacity(0.7), radius: 2.5))
                                l.fill(p, with: .color(Color(hex: "#ff9a2e")))
                            }
                        } else {
                            c.fill(p, with: .color(Color(hex: "#ff8a1e").opacity(0.08)))
                        }
                    }
                }
            }
            .frame(width: 3 * 19 + 2 * 5 + 10, height: 33 + 10)
            .padding(-5)
            Text(unit).font(.mono(9, .bold)).tracking(0.9).foregroundStyle(Color(hex: unit == "BPM" ? "#ff9a2e" : "#ffb45e").opacity(0.75))
                .frame(width: 34, alignment: .leading).padding(.bottom, 1)
        }
        .padding(.vertical, 5).padding(.leading, 11).padding(.trailing, 9)
        .background(RoundedRectangle(cornerRadius: 5).fill(LinearGradient(colors: [Color(hex: "#0b0705"), Color(hex: "#160d07")], startPoint: .top, endPoint: .bottom)))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.black, lineWidth: 1))
    }
}

extension String {
    func leftPad(_ n: Int) -> String { count >= n ? self : String(repeating: " ", count: n - count) + self }
}
