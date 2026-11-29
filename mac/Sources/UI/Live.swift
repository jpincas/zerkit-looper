import AppKit
import SwiftUI

// The parts of the panel that move with time (playheads, lights) are Core Animation layers moved by
// the display tick, outside SwiftUI: redrawing SwiftUI's view tree 60 times a second to move a line
// costs a third of a core; moving a layer costs nothing.

/// Every live layer on screen; the display tick updates them all.
final class Live {
    static let shared = Live()
    private var views = NSHashTable<LiveNSView>.weakObjects()
    func add(_ v: LiveNSView) { views.add(v) }
    func tick() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for v in views.allObjects { v.update() }
        CATransaction.commit()
    }
}

class LiveNSView: NSView {
    var onUpdate: (LiveNSView) -> Void = { _ in }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        Live.shared.add(self)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }     // clicks go through
    override var isFlipped: Bool { true }
    func update() { onUpdate(self) }
}

/// A vertical line at a fraction across the view (after `inset` points), hidden at nil.
struct LiveLine: View {
    @Environment(\.snapshot) private var snapshot
    let fraction: () -> Double?
    let color: () -> NSColor
    var width: CGFloat = 1.5
    var inset: CGFloat = 0

    var body: some View {
        if snapshot {
            GeometryReader { g in
                if let f = fraction() {
                    Rectangle().fill(Color(nsColor: color())).frame(width: width, height: g.size.height)
                        .offset(x: (inset + CGFloat(f) * (g.size.width - inset)).rounded())
                }
            }
        } else {
            LiveLineRep(fraction: fraction, color: color, width: width, inset: inset)
        }
    }
}

private struct LiveLineRep: NSViewRepresentable {
    let fraction: () -> Double?
    let color: () -> NSColor
    let width: CGFloat
    let inset: CGFloat

    func makeNSView(context: Context) -> LiveNSView {
        let v = LiveNSView()
        let line = CALayer()
        v.layer?.addSublayer(line)
        configure(v)
        return v
    }
    func updateNSView(_ v: LiveNSView, context: Context) { configure(v) }
    private func configure(_ v: LiveNSView) {
        let fraction = self.fraction, color = self.color, width = self.width, inset = self.inset
        v.onUpdate = { v in
            guard let line = v.layer?.sublayers?.first else { return }
            if let f = fraction() {
                line.isHidden = false
                line.backgroundColor = color().cgColor
                let scale = v.window?.backingScaleFactor ?? 2
                let x = ((inset + CGFloat(f) * (v.bounds.width - inset)) * scale).rounded() / scale
                line.frame = CGRect(x: x, y: 0, width: width, height: v.bounds.height)
            } else {
                line.isHidden = true
            }
        }
        v.update()
    }
}

/// A light: a dot (with a soft glow when on), or a fill over a rounded rect.
struct LiveLight: View {
    @Environment(\.snapshot) private var snapshot
    enum Shape { case dot(size: CGFloat), fill(radius: CGFloat) }
    let shape: Shape
    let color: () -> NSColor?          // nil: off

    var body: some View {
        if snapshot {
            switch shape {
            case .dot(let s): Circle().fill(color().map { Color(nsColor: $0) } ?? Color(hex: "#2a2f39")).frame(width: s, height: s)
            case .fill: Color.clear
            }
        } else {
            LiveLightRep(shape: shape, color: color)
        }
    }
}

private struct LiveLightRep: NSViewRepresentable {
    let shape: LiveLight.Shape
    let color: () -> NSColor?

    func makeNSView(context: Context) -> LiveNSView {
        let v = LiveNSView()
        v.layer?.addSublayer(CALayer())      // glow
        v.layer?.addSublayer(CALayer())      // the light
        configure(v)
        return v
    }
    func updateNSView(_ v: LiveNSView, context: Context) { configure(v) }
    private func configure(_ v: LiveNSView) {
        let shape = self.shape, color = self.color
        let off = NSColor(Color(hex: "#2a2f39")).cgColor
        v.onUpdate = { v in
            guard let ls = v.layer?.sublayers, ls.count == 2 else { return }
            let glow = ls[0], light = ls[1], c = color()
            switch shape {
            case .dot(let s):
                let r = CGRect(x: (v.bounds.width - s) / 2, y: (v.bounds.height - s) / 2, width: s, height: s)
                light.frame = r
                light.cornerRadius = s / 2
                light.backgroundColor = c?.cgColor ?? off
                glow.frame = r.insetBy(dx: -3, dy: -3)
                glow.cornerRadius = (s + 6) / 2
                glow.backgroundColor = c?.withAlphaComponent(0.35).cgColor
                glow.isHidden = c == nil
            case .fill(let radius):
                glow.isHidden = true
                light.frame = v.bounds
                light.cornerRadius = radius
                light.backgroundColor = c?.cgColor
                light.isHidden = c == nil
            }
        }
        v.update()
    }
}
