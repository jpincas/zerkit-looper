import Foundation
import ZerkitCore

/// Audio tracks (main.js): a track playing an audio instrument records that input. The take starts on
/// the first sound while armed and closes on a bar line like any other; the clip is cut from the
/// input's history, shifted back by the latencies so it sits on the beat.
extension Looper {
    static let threshold: Float = 0.02           // about -34 dBFS: what counts as "the first sound"

    /// The open input for a device name (opened once, then kept).
    func input(named name: String) -> AudioInput? {
        if let i = inputs[name] { return i }
        guard let dev = AudioInputs.devices().first(where: { $0.name == name }), let i = AudioInput(device: dev) else { return nil }
        inputs[name] = i
        return i
    }

    /// An audio track listens to its audio instrument's input, found by name.
    func connectAudioInput(_ t: Int) {
        let d = inst(t)
        guard d.kind == .audio else { return }
        guard let name = d.input else { return showToast("“\(d.name)” has no input: set one in the Audio page", warn: true) }
        guard input(named: name) != nil else { return showToast("“\(d.name)”: its input “\(name)” isn't connected", warn: true) }
    }

    func trackInput(_ t: Int) -> AudioInput? {
        let d = inst(t)
        guard d.kind == .audio, let name = d.input else { return nil }
        return inputs[name]
    }

    func setUpAudioTracks() {
        engine.onClose = { [weak self] t, start, end, pass in self?.takeClosed(t, start, end, pass) }
        engine.onDubEnd = { [weak self] t, start, end, pass in self?.dubEnded(t, start, end, pass) }
    }

    /// Every scheduler tick: an armed audio track starts its take on the first sound, and takes
    /// waiting for the input to catch up get their audio.
    func audioTick() {
        if engine.rec == .armed, isAudio(engine.recTrack), let input = trackInput(engine.recTrack), let cap = input.capture {
            let written = zk_capture_written(cap)
            if armedFrom < 0 || armedTrack != engine.recTrack { armedFrom = written; armedTrack = engine.recTrack }
            let f = zk_capture_find(cap, armedFrom, Self.threshold)
            armedFrom = f >= 0 ? written : written
            if f >= 0 {
                let host = zk_capture_time_of(cap, f) - input.latency
                engine.startTake(at: audio.heardAt(host: host))
                armedFrom = -1
            }
        } else {
            armedFrom = -1
        }
        pendingAudio = pendingAudio.filter { !$0() }
    }

    /// A take's length is fixed: its clip, cut from the input once it has all of it.
    private func takeClosed(_ t: Int, _ startBeat: Double, _ endBeat: Double, _ pass: Int) {
        guard isAudio(t), let input = trackInput(t), let cap = input.capture else { return }
        let seconds = (endBeat - startBeat) * 60 / engine.bpm
        let from = zk_capture_frame_at(cap, audio.hostTime(engine.timeAt(startBeat)) + input.latency)
        let n = Int(seconds * input.sampleRate)
        let clip = Clip(pass: pass, seconds: seconds, id: Self.clipId())
        engine.tracks[t].clips.append(clip)
        pendingAudio.append { [weak self] in
            guard let self, self.engine.tracks[t].clips.contains(where: { $0 === clip }) else { return true }   // undone meanwhile
            let r = input.read(from: from, frames: n)
            if !r.complete { return false }
            self.setClipAudio(clip, left: r.left, right: r.right, sampleRate: input.sampleRate)
            self.engine.joinClip(t, clip)
            return true
        }
    }

    /// An overdub pass ended: everything played from its start to its end, folded onto the loop
    /// (passes that went round more than once add up) as a new layer, which undo can take off.
    private func dubEnded(_ t: Int, _ startBeat: Double, _ endBeat: Double, _ pass: Int) {
        guard isAudio(t), let input = trackInput(t), let cap = input.capture, let loop = engine.tracks[t].loop else { return }
        let spb = 60 / engine.bpm, sr = input.sampleRate
        let from = zk_capture_frame_at(cap, audio.hostTime(engine.timeAt(startBeat)) + input.latency)
        let n = Int((endBeat - startBeat) * spb * sr)
        let len = Int(loop.length * spb * sr)
        let pos = Int(mod(startBeat - loop.origin, loop.length) * spb * sr)
        pendingAudio.append { [weak self] in
            guard let self else { return true }
            let r = input.read(from: from, frames: n)
            if !r.complete { return false }
            var l = [Float](repeating: 0, count: len), rr = [Float](repeating: 0, count: len)
            var j = pos % max(1, len)
            for i in 0..<n {
                l[j] += r.left[i]
                rr[j] += r.right[i]
                j += 1
                if j == len { j = 0 }
            }
            let clip = Clip(pass: pass, seconds: loop.length * spb, id: Self.clipId())
            self.setClipAudio(clip, left: l, right: rr, sampleRate: sr)
            self.engine.addClip(t, clip)
            return true
        }
    }

    private static var clipCount = 0
    static func clipId() -> String {
        clipCount += 1
        return "\(String(Int(Date().timeIntervalSince1970 * 1000), radix: 36))-\(clipCount)"
    }
}
