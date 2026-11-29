import Foundation

// The synth's and FX's layouts, presets and knob readouts, exported from the browser version's
// own modules (tools/export_presets.mjs -> Resources/presets.json).

struct KnobParam: Codable {
    let name: String
    let steps: Int          // 0: continuous; else the number of stops
    let labels: [String]    // the readout at 0, 0.01, ... 1
    func label(_ v: Double) -> String { labels[max(0, min(labels.count - 1, Int((v * Double(labels.count - 1)).rounded())))] }
}

struct PresetRow: Codable {
    let kind: String
    let color: String
    let code: Int
    let presets: [String]
}

// ---- the synth ------------------------------------------------------------------------------------

struct SynthSection: Codable { let name: String; let color: String; let code: Int }

struct SynthColDef: Codable {
    let id: String
    let name: String
    let section: String
    let main: KnobParam
    let params: [KnobParam]
}

struct VoiceKnob: Codable { let id: String; let name: String; let dflt: Double; let labels: [String] }

struct SynthCol: Codable, Equatable {
    var on: Bool
    var main: Double
    var p: [Double]
}

/// A track's synth settings: saved with the project, as in the browser.
struct SynthSettings: Codable, Equatable {
    var preset: String
    var edited: Bool
    var mode: String        // poly, mono, legato
    var glide: Double
    var velocity: Double
    var volume: Double
    var cols: [String: SynthCol]

    static let colIds = ["saw", "square", "sine", "noise", "filter", "fenv", "amp", "lfo"]

    /// The core's parameters (zerkit.h: col*5 + on, main, p0-2; then mode, glide, velocity, volume).
    var params: [Float] {
        var out = [Float](repeating: 0, count: 44)
        for (c, id) in Self.colIds.enumerated() {
            guard let col = cols[id] else { continue }
            out[c * 5] = col.on ? 1 : 0
            out[c * 5 + 1] = Float(col.main)
            for k in 0..<3 { out[c * 5 + 2 + k] = Float(k < col.p.count ? col.p[k] : 0) }
        }
        out[40] = Float(["poly", "mono", "legato"].firstIndex(of: mode) ?? 0)
        out[41] = Float(glide)
        out[42] = Float(velocity)
        out[43] = Float(volume)
        return out
    }

    /// Settings from a project (anything missing gets its default).
    static func read(_ any: Any?) -> SynthSettings {
        var out = Presets.shared.synthPreset(0)
        guard let s = any as? [String: Any] else { return out }
        if let v = s["preset"] as? String { out.preset = v }
        if let v = s["edited"] as? Bool { out.edited = v }
        if let v = s["mode"] as? String, ["poly", "mono", "legato"].contains(v) { out.mode = v }
        if let v = s["glide"] as? Double { out.glide = v }
        if let v = s["velocity"] as? Double { out.velocity = v }
        if let v = s["volume"] as? Double { out.volume = v }
        let cols = s["cols"] as? [String: Any] ?? [:]
        for id in colIds {
            guard let c = cols[id] as? [String: Any], var col = out.cols[id] else { continue }
            col.on = c["on"] as? Bool ?? false
            col.main = c["main"] as? Double ?? col.main
            let p = c["p"] as? [Double] ?? []
            for k in 0..<3 where k < p.count { col.p[k] = p[k] }
            out.cols[id] = col
        }
        return out
    }

    var json: [String: Any] {
        ["preset": preset, "edited": edited, "mode": mode, "glide": glide, "velocity": velocity, "volume": volume,
         "cols": cols.mapValues { ["on": $0.on, "main": $0.main, "p": $0.p] as [String: Any] }]
    }
}

// ---- FX ---------------------------------------------------------------------------------------------

struct PedalDef: Codable {
    let id: String
    let name: String
    let color: String
    let code: Int
    let params: [KnobParam]
}

struct Pedal: Codable, Equatable {
    var on: Bool
    var mix: Double
    var p: [Double]
}

/// A track's pedalboard: saved with the project.
struct FxSettings: Codable, Equatable {
    var on: Bool
    var preset: String
    var edited: Bool
    var pedals: [String: Pedal]

    static let pedalIds = ["comp", "drive", "filter", "chorus", "phaser", "trem", "delay", "reverb"]

    /// The core's parameters (zerkit.h: pedal*5 + on, mix, p0-2; then 40 = the board on).
    var params: [Float] {
        var out = [Float](repeating: 0, count: 41)
        for (i, id) in Self.pedalIds.enumerated() {
            guard let p = pedals[id] else { continue }
            out[i * 5] = p.on ? 1 : 0
            out[i * 5 + 1] = Float(p.mix)
            for k in 0..<3 { out[i * 5 + 2 + k] = Float(k < p.p.count ? p.p[k] : 0) }
        }
        out[40] = on ? 1 : 0
        return out
    }

    var anyOn: Bool { on && pedals.values.contains { $0.on } }
    var onNames: [String] {
        Presets.shared.pedals.filter { pedals[$0.id]?.on == true }.map(\.name)
    }

    /// Settings from a project: this shape, or the earlier delay + reverb one.
    static func read(_ any: Any?) -> FxSettings {
        guard let s = any as? [String: Any] else { return Presets.shared.fxPreset(0) }
        var out = Presets.shared.fxPreset(0)
        out.on = s["on"] as? Bool ?? true
        out.preset = s["preset"] as? String ?? "Custom"
        out.edited = s["edited"] as? Bool ?? false
        for id in pedalIds { out.pedals[id]?.on = false }
        if let pedals = s["pedals"] as? [String: Any] {
            for id in pedalIds {
                guard let p = pedals[id] as? [String: Any], var ped = out.pedals[id] else { continue }
                ped.on = p["on"] as? Bool ?? false
                ped.mix = p["mix"] as? Double ?? ped.mix
                let v = p["p"] as? [Double] ?? []
                for k in 0..<3 where k < v.count { ped.p[k] = v[k] }
                out.pedals[id] = ped
            }
        } else {
            if let d = s["delay"] as? [String: Any] {
                out.pedals["delay"] = Pedal(on: d["on"] as? Bool ?? false, mix: d["mix"] as? Double ?? 0.3,
                                            p: [d["time"] as? Double ?? 0.3, d["feedback"] as? Double ?? 0.3, d["tone"] as? Double ?? 0.6])
            }
            if let r = s["reverb"] as? [String: Any] {
                out.pedals["reverb"] = Pedal(on: r["on"] as? Bool ?? false, mix: r["mix"] as? Double ?? 0.3,
                                             p: [r["decay"] as? Double ?? 0.4, r["tone"] as? Double ?? 0.6, r["predelay"] as? Double ?? 0.1])
            }
        }
        return out
    }

    var json: [String: Any] {
        ["on": on, "preset": preset, "edited": edited,
         "pedals": pedals.mapValues { ["on": $0.on, "mix": $0.mix, "p": $0.p] as [String: Any] }]
    }
}

// ---- the file ------------------------------------------------------------------------------------

final class Presets {
    static let shared = Presets()

    struct SynthPart: Codable {
        let sections: [String: SynthSection]
        let cols: [SynthColDef]
        let voiceKnobs: [VoiceKnob]
        let modes: [String]
        let presetRows: [PresetRow]
        let presets: [SynthSettings]
    }
    struct FxPart: Codable {
        let pedals: [PedalDef]
        let mixLabels: [String]
        let presetRows: [PresetRow]
        let presets: [FxSettings]
    }
    struct File: Codable { let synth: SynthPart; let fx: FxPart }

    let synth: SynthPart
    let fx: FxPart
    var pedals: [PedalDef] { fx.pedals }

    private init() {
        let url = Bundle.main.url(forResource: "presets", withExtension: "json")
        do {
            let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url!))
            synth = file.synth
            fx = file.fx
        } catch {
            fatalError("presets.json: \(error)")
        }
    }

    func synthPreset(_ i: Int) -> SynthSettings { synth.presets[max(0, min(synth.presets.count - 1, i))] }
    func fxPreset(_ i: Int) -> FxSettings { fx.presets[max(0, min(fx.presets.count - 1, i))] }
}
