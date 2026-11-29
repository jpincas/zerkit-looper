import Foundation
import ZerkitCore

extension Looper {
    /// A clip from audio: handed to the core (as a one-zone sample set) and kept for saving.
    func makeClip(pass: Int, seconds: Double, id: String, audio: AudioFileReader) -> Clip {
        let c = Clip(pass: pass, seconds: seconds, id: id)
        setClipAudio(c, left: audio.left, right: audio.right, sampleRate: audio.sampleRate)
        return c
    }

    func setClipAudio(_ c: Clip, left: [Float], right: [Float]?, sampleRate: Double) {
        c.left = left
        c.right = right
        c.sampleRate = sampleRate
        let set = zk_samples_create(1)!
        left.withUnsafeBufferPointer { l in
            if let right {
                right.withUnsafeBufferPointer { r in
                    _ = zk_samples_set_zone(set, 0, l.baseAddress, r.baseAddress, Int64(left.count), sampleRate, 60, 0, 127, 0, 127)
                }
            } else {
                _ = zk_samples_set_zone(set, 0, l.baseAddress, nil, Int64(left.count), sampleRate, 60, 0, 127, 0, 127)
            }
        }
        c.samples = set
        c.audioForPeaks = zip(left, right ?? left).map { max(abs($0), abs($1)) }
        c.peakCache = []
    }

    // ---- audio instruments: a named audio input, kept on this Mac ---------------------------------

    private static let audioColors = ["#c9d46a", "#e0a95a", "#6ad4b8", "#d48ae0", "#8ab4f8", "#e07a7a"]

    @discardableResult
    func ensureAudioInstrument(name: String, input: String?) -> String {
        let key = "audio:\(name)"
        if registry[key] == nil {
            let d = InstrumentDef(key: key, name: name, color: colorFor(name, Self.audioColors, seed: 3), kind: .audio)
            d.input = input
            registry.add(d)
            if audioOn[key] == nil { audioOn[key] = true }
            saveAudioInstruments()
        }
        return key
    }

    func saveAudioInstruments() {
        let list = registry.all.filter { $0.kind == .audio }.map { ["name": $0.name, "input": $0.input ?? ""] }
        UserDefaults.standard.set(list, forKey: "audioInstruments")
    }

    func loadAudioInstruments() {
        for a in UserDefaults.standard.array(forKey: "audioInstruments") as? [[String: String]] ?? [] {
            guard let name = a["name"] else { continue }
            let key = "audio:\(name)"
            let d = InstrumentDef(key: key, name: name, color: colorFor(name, Self.audioColors, seed: 3), kind: .audio)
            d.input = a["input"].flatMap { $0.isEmpty ? nil : $0 }
            registry.add(d)
            if audioOn[key] == nil { audioOn[key] = true }
        }
    }

    // ---- your own kits and instruments, in the projects folder --------------------------------------

    /// Kits/<name>.zkit and Instruments/<name>.zinst in the projects folder, as the browser kept them.
    func loadUserSounds() {
        let root = session.folder, fm = FileManager.default
        for (sub, ext) in [("Kits", ".zkit"), ("Instruments", ".zinst")] {
            let dir = root.appendingPathComponent(sub)
            for f in ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() where f.hasSuffix(ext) {
                let url = dir.appendingPathComponent(f)
                let name = String(f.dropLast(ext.count))
                guard let d = ext == ".zkit" ? Instruments.readKit(url, fallbackName: name) : Instruments.readInstrument(url) else { continue }
                if let old = registry[d.key], old.builtIn { continue }   // a built-in of the same name wins
                if let old = registry[d.key], let s = old.samples { audio.retire(s) }
                registry.add(d)
                if d.kind == .kit, kitOn[d.key] == nil { kitOn[d.key] = true }
                if d.kind == .sampled, presetOn[d.key] == nil { presetOn[d.key] = true }
                for t in 0..<Self.trackCount where audio.instruments[t] == d.key { audio.setInstrument(t, d.key) }
            }
        }
    }
}
