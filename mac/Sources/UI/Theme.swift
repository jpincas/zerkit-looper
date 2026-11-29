import AppKit
import SwiftUI

/// The panel's colours (styles.css).
enum Theme {
    static let page = "#6f7072"       // round the panel
    static let bg = "#0b0d11"         // insets inside the panel
    static let body = "#15181e"       // the panel's face
    static let panel2 = "#1f232c"     // buttons
    static let pad = "#22262f"
    static let line = "#2a2f3a"
    static let text = "#e6e8ec"
    static let muted = "#7d8594"
    static let slate = "#8792a6"      // the panel's own colour, lit
    static let accent = "#f2b33d"
    static let rec = "#ff5f5f"
    static let go = "#4fd16b"

    static func c(_ hex: String) -> Color { Color(hex: hex) }
}

/// CSS's color-mix(in srgb, a pct%, b).
func mix(_ a: String, _ pct: Double, _ b: String) -> Color {
    let x = rgb(a), y = rgb(b), p = pct / 100
    return Color(red: x.0 * p + y.0 * (1 - p), green: x.1 * p + y.1 * (1 - p), blue: x.2 * p + y.2 * (1 - p))
}

func rgb(_ hex: String) -> (Double, Double, Double) {
    var s = hex
    if s.hasPrefix("#") { s.removeFirst() }
    let v = UInt32(s.prefix(6), radix: 16) ?? 0xFFFFFF
    return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
}

extension Font {
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

/// The small pictures for instrument types (styles.css's --icon-*), drawn in a 28 x 14 box.
enum IconKind { case keys, pads, wave, midi, synth }

struct TypeIcon: View, Equatable {
    let kind: IconKind
    var color: Color = .white
    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 28, sy = size.height / 14
            func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }
            func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double = 0) -> Path {
                Path(roundedRect: CGRect(x: x * sx, y: y * sy, width: w * sx, height: h * sy), cornerRadius: r * sx)
            }
            let lw = 1.5 * min(sx, sy)
            switch kind {
            case .keys:
                ctx.stroke(rect(0.75, 0.75, 26.5, 12.5, 1.5), with: .color(color), lineWidth: lw)
                var lines = Path()
                for x in [4.75, 8.75, 16.75, 20.75, 24.75] { lines.move(to: p(x, 8)); lines.addLine(to: p(x, 13)) }
                lines.move(to: p(12.75, 1)); lines.addLine(to: p(12.75, 13))
                ctx.stroke(lines, with: .color(color), lineWidth: lw * 0.67)
                for x in [3.45, 7.45, 15.45, 19.45, 23.45] { ctx.fill(rect(x, 1, 2.6, 7.5, 0.4), with: .color(color)) }
            case .pads:
                for (x, y) in [(0.25, 0.25), (7.5, 0.25), (14.75, 0.25), (22, 0.25), (0.25, 7.5), (7.5, 7.5), (14.75, 7.5), (22, 7.5)] {
                    ctx.fill(rect(x, y, 6, 6, 1.3), with: .color(color))
                }
            case .wave:
                var path = Path()
                let pts: [(Double, Double)] = [(1, 7), (4, 7), (6, 2), (9, 12), (12, 0), (15, 12), (18, 3), (20, 9), (22, 6), (27, 6)]
                path.move(to: p(pts[0].0, pts[0].1))
                for q in pts.dropFirst() { path.addLine(to: p(q.0, q.1)) }
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.6 * min(sx, sy), lineCap: .round, lineJoin: .round))
            case .midi:
                ctx.stroke(Path(ellipseIn: CGRect(x: (14 - 6.2) * sx, y: (7 - 6.2) * sy, width: 12.4 * sx, height: 12.4 * sy)), with: .color(color), lineWidth: 1.4 * min(sx, sy))
                ctx.fill(rect(12.7, 0.3, 2.6, 2.6), with: .color(color))
                for (x, y) in [(10.4, 7.0), (11.45, 9.55), (14.0, 10.6), (16.55, 9.55), (17.6, 7.0)] {
                    ctx.fill(Path(ellipseIn: CGRect(x: (x - 1) * sx, y: (y - 1) * sy, width: 2 * sx, height: 2 * sy)), with: .color(color))
                }
            case .synth:
                var path = Path()
                let pts: [(Double, Double)] = [(1, 12), (7, 2), (7, 12), (13, 2), (13, 12), (15.5, 12), (15.5, 2), (21, 2), (21, 12), (26.5, 12), (26.5, 2)]
                path.move(to: p(pts[0].0, pts[0].1))
                for q in pts.dropFirst() { path.addLine(to: p(q.0, q.1)) }
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.6 * min(sx, sy), lineCap: .round, lineJoin: .round))
            }
        }
    }
}

extension InstrumentKind {
    var icon: IconKind {
        switch self {
        case .sampled: .keys
        case .kit: .pads
        case .audio: .wave
        case .midi: .midi
        case .synth: .synth
        }
    }
}

/// True while the view is being rendered for a snapshot (ImageRenderer can't draw AppKit views).
private struct SnapshotKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var snapshot: Bool {
        get { self[SnapshotKey.self] }
        set { self[SnapshotKey.self] = newValue }
    }
}

extension View {
    /// Scroll-wheel turns over this view (one call per notch; `shift`: Shift was held).
    func onScrollWheel(_ f: @escaping (_ dy: CGFloat, _ shift: Bool) -> Void) -> some View { modifier(ScrollWheel(f: f)) }
}

private struct ScrollWheel: ViewModifier {
    @Environment(\.snapshot) private var snapshot
    let f: (CGFloat, Bool) -> Void
    func body(content: Content) -> some View {
        if snapshot { content } else { content.overlay(ScrollCatcher(onScroll: f)) }
    }
}

/// A vertical scroll view, drawn as a plain stack in snapshots (ImageRenderer can't draw scroll views).
struct Scroll<Content: View>: View {
    @Environment(\.snapshot) private var snapshot
    @ViewBuilder var content: () -> Content
    var body: some View {
        if snapshot { VStack(spacing: 0) { content(); Spacer(minLength: 0) } } else { ScrollView { content() } }
    }
}

/// Catches the scroll wheel over a view (SwiftUI has no modifier for it on the Mac).
struct ScrollCatcher: NSViewRepresentable {
    let onScroll: (_ dy: CGFloat, _ shift: Bool) -> Void

    func makeNSView(context: Context) -> NSView { View(onScroll: onScroll) }
    func updateNSView(_ nsView: NSView, context: Context) { (nsView as? View)?.onScroll = onScroll }

    final class View: NSView {
        var onScroll: (CGFloat, Bool) -> Void
        private var acc: CGFloat = 0
        init(onScroll: @escaping (CGFloat, Bool) -> Void) {
            self.onScroll = onScroll
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func scrollWheel(with e: NSEvent) {
            // Trackpads send many small deltas: step once per few points; mice once per notch.
            let d = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 6
            acc += d
            while abs(acc) >= 6 {
                onScroll(acc > 0 ? 1 : -1, e.modifierFlags.contains(.shift))
                acc -= acc > 0 ? 6 : -6
            }
        }
    }
}
