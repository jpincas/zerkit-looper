import SwiftUI

/// The vertical axis of a track's roll.
struct RollRows {
    let key: String                  // what it shows (for telling when a redraw is needed)
    let count: Int
    let rowOf: (Int) -> Int          // a note's row (0 at the bottom), or -1 off screen
    let label: (Int) -> String
    let major: (Int) -> Bool         // always labelled, even when rows are too thin for all
    let black: (Int) -> Bool         // shaded as a black-key row

    static let audio = RollRows(key: "audio", count: 1, rowOf: { _ in -1 }, label: { _ in "" }, major: { _ in false }, black: { _ in false })
}

/// The piano roll for one track: rows of pitches, bars across, a moving playhead (roll.js). The
/// rows, grid and notes are drawn again only when they change; the playhead moves over them.
struct RollView: View {
    let view: Engine.View
    let beatsPerBar: Double
    let rows: RollRows
    let color: String
    /// Where the playhead is now (0-1 across the timeline) and whether it's recording.
    let head: () -> (Double, Bool)

    static let gutter: CGFloat = 52, ruler: CGFloat = 18

    var body: some View {
        ZStack(alignment: .topLeading) {
            RollGrid(view: view, beatsPerBar: beatsPerBar, rows: rows, color: color).equatable()
            LiveLine(fraction: { head().0 }, color: { NSColor(Color(hex: head().1 ? "#ff5f5f" : "#e9ecf1")) }, width: 1.5, inset: Self.gutter)
        }
    }
}

struct RollGrid: View, Equatable {
    let view: Engine.View
    let beatsPerBar: Double
    let rows: RollRows
    let color: String

    static func == (a: RollGrid, b: RollGrid) -> Bool {
        a.view.span == b.view.span && a.view.recording == b.view.recording && a.view.notes == b.view.notes && a.view.clips == b.view.clips
            && a.beatsPerBar == b.beatsPerBar && a.rows.key == b.rows.key && a.color == b.color
    }

    private static let gutter = RollView.gutter, ruler = RollView.ruler

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height, G = Self.gutter, R = Self.ruler
            let gw = w - G
            let rowH = (h - R) / CGFloat(rows.count)
            let span = max(view.span, 0.001)
            func x(_ beat: Double) -> CGFloat { G + CGFloat(beat / span) * gw }
            func rowY(_ i: Int) -> CGFloat { R + CGFloat(rows.count - 1 - i) * rowH }

            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: "#101217")))
            let labelAll = rowH >= 14
            for i in 0..<rows.count {
                let y = rowY(i)
                ctx.fill(Path(CGRect(x: G, y: y, width: gw, height: rowH)), with: .color(Color(hex: rows.black(i) ? "#111419" : "#161a21")))
                if labelAll || rows.major(i) {
                    ctx.draw(Text(rows.label(i)).font(.mono(11)).foregroundColor(Color(hex: "#7d8594")), at: CGPoint(x: 8, y: y + rowH / 2), anchor: .leading)
                }
            }
            ctx.fill(Path(CGRect(x: G, y: 0, width: gw, height: R)), with: .color(Color(hex: view.recording ? "#3a1a1d" : "#1b1f27")))

            // Grid
            var b = 0.0
            while b <= span + 1e-9 {
                let isBar = b.truncatingRemainder(dividingBy: beatsPerBar) == 0
                let px = x(b).rounded() + 0.5
                var p = Path()
                p.move(to: CGPoint(x: px, y: isBar ? 0 : R))
                p.addLine(to: CGPoint(x: px, y: h))
                ctx.stroke(p, with: .color(.white.opacity(isBar ? 0.16 : 0.05)), lineWidth: 1)
                if isBar && b < span {
                    ctx.draw(Text("\(Int(b / beatsPerBar) + 1)").font(.mono(10)).foregroundColor(Color(hex: "#7d8594")), at: CGPoint(x: px + 5, y: R / 2), anchor: .leading)
                }
                b += 1
            }

            // Notes (repeats of shorter loops are "ghost")
            let inset: CGFloat = rowH > 6 ? 1.5 : 0.5
            for n in view.notes {
                let r = rows.rowOf(n.note)
                if r < 0 { continue }
                let fill = Color(hex: n.held || view.recording ? "#ff5f5f" : color).opacity(n.ghost ? 0.38 : 1)
                let y = rowY(r) + inset, hgt = max(1, rowH - inset * 2)
                let x0 = x(n.start)
                let rad = min(3, hgt / 2)
                ctx.fill(Path(roundedRect: CGRect(x: x0 + 1, y: y, width: max(3, x(min(n.start + n.dur, span)) - x0 - 2), height: hgt), cornerRadius: rad), with: .color(fill))
                if n.start + n.dur > span {   // runs past the end: wraps round to the start
                    ctx.fill(Path(roundedRect: CGRect(x: x(0) + 1, y: y, width: max(3, x(n.start + n.dur - span) - x(0) - 2), height: hgt), cornerRadius: rad), with: .color(fill))
                }
            }

            // Audio clips: a waveform across the whole lane, one per pass of the loop.
            let mid = R + (h - R) / 2, amp = (h - R) / 2 - 6
            for c in view.clips {
                let x0 = x(c.start), x1 = x(c.start + c.len), n = max(1, Int((x1 - x0).rounded()))
                let peaks = c.clip.peaks(n)
                let fill = Color(hex: color).opacity(c.ghost ? 0.38 : 1)
                if peaks.isEmpty {
                    ctx.fill(Path(CGRect(x: max(G, x0), y: mid - 0.5, width: min(x1, w) - max(G, x0), height: 1)), with: .color(fill))
                    continue
                }
                var p = Path()
                for i in 0..<n {
                    let px = x0 + CGFloat(i)
                    if px < G || px >= w { continue }
                    let a = max(0.5, min(1, CGFloat(peaks[i]).squareRoot()) * amp)
                    p.addRect(CGRect(x: px, y: mid - a, width: 1, height: a * 2))
                }
                ctx.fill(p, with: .color(fill))
            }
        }
    }
}

/// The little sequencer in each track button: the track's own loop, 4 bars at a time, notes across
/// its own pitch range (kits: a row per drum used), audio as its waveform, and a faint playhead.
struct MiniRoll: View {
    let engine: Engine
    let track: Int
    let color: String
    let kit: Bool

    var body: some View {
        let t = engine.tracks[track]
        if let loop = t.loop {
            let L = loop.length, W = min(L, 4 * engine.beatsPerBar)
            let pos = engine.playing ? engine.trackPos(track, engine.beat()) : 0
            let from = (pos / W).rounded(.down) * W
            ZStack {
                MiniGrid(notes: t.notes.compactMap { n in n.dur.map { (n.note, n.start, $0) } }, clips: t.clips.filter { $0.audioForPeaks != nil },
                         L: L, W: W, from: from, color: color, kit: kit).equatable()
                LiveLine(fraction: { [engine, track] in
                    guard engine.playing, engine.tracks[track].loop != nil else { return nil }
                    let p = engine.trackPos(track, engine.beat())
                    return (p - (p / W).rounded(.down) * W) / W
                }, color: { NSColor(Color(hex: "#e9ecf1").opacity(0.55)) }, width: 1)
            }
        }
    }
}

struct MiniGrid: View, Equatable {
    let notes: [(Int, Double, Double)]
    let clips: [Clip]
    let L: Double, W: Double, from: Double
    let color: String
    let kit: Bool

    static func == (a: MiniGrid, b: MiniGrid) -> Bool {
        a.L == b.L && a.W == b.W && a.from == b.from && a.color == b.color && a.kit == b.kit && a.notes.count == b.notes.count
            && zip(a.notes, b.notes).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }
            && a.clips.count == b.clips.count && zip(a.clips, b.clips).allSatisfy { $0 === $1 }
    }

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            func x(_ b: Double) -> CGFloat { CGFloat((b - from) / W) * w }
            let fill = Color(hex: color)
            if !clips.isEmpty {
                let n = max(1, Int((w * CGFloat(L / W)).rounded())), mid = h / 2
                for c in clips {
                    let peaks = c.peaks(n)
                    if peaks.isEmpty { continue }
                    let i0 = Int((from / L * Double(n)).rounded())
                    var p = Path()
                    for i in 0..<Int(min(w, x(L))) where i0 + i < peaks.count {
                        let a = max(0.5, min(1, CGFloat(peaks[i0 + i]).squareRoot()) * (mid - 1))
                        p.addRect(CGRect(x: CGFloat(i), y: mid - a, width: 1, height: a * 2))
                    }
                    ctx.fill(p, with: .color(fill.opacity(0.8)))
                }
            }
            if !notes.isEmpty {
                let used = Array(Set(notes.map(\.0))).sorted()
                let row: (Int) -> Int = kit ? { used.firstIndex(of: $0) ?? 0 } : { $0 }
                let lo = row(used.first!), hi = row(used.last!)
                let range = Double(max(hi - lo, kit ? 3 : 6))
                let bar = max(1.5, min(3, h / CGFloat(range + 1)))
                let pad = (range - Double(hi - lo)) / 2
                var p = Path()
                for n in notes where n.1 >= from && n.1 < from + W {
                    let y = h - bar - CGFloat((Double(row(n.0) - lo) + pad) / range) * (h - bar)
                    let x0 = x(n.1)
                    p.addRect(CGRect(x: x0, y: y, width: max(1.5, min(x(n.1 + n.2), w) - x0 - 0.5), height: bar))
                }
                ctx.fill(p, with: .color(fill.opacity(0.9)))
            }
        }
    }
}

extension Clip {
    /// Peaks for drawing, n of them across the clip (worked out once per size).
    func peaks(_ n: Int) -> [Float] {
        guard n > 0, let all = audioForPeaks else { return [] }
        if peakCache.count == n { return peakCache }
        var out = [Float](repeating: 0, count: n)
        let step = Double(all.count) / Double(n)
        for i in 0..<n {
            var m: Float = 0
            var j = Int(Double(i) * step)
            let e = min(all.count, Int(Double(i + 1) * step))
            while j < e { m = max(m, abs(all[j])); j += 1 }
            out[i] = m
        }
        peakCache = out
        return out
    }
}
