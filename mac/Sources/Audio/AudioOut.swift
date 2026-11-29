import AVFoundation
import Foundation
import ZerkitCore

/// What the Engine plays through (engine.js's `out`).
protocol LooperOut: AnyObject {
    func now() -> Double
    func noteOn(_ track: Int, _ note: Int, _ vel: Int)
    func noteOff(_ track: Int, _ note: Int)
    func playNote(_ track: Int, _ note: Int, _ vel: Int, _ on: Double, _ off: Double)
    func playClip(_ track: Int, _ clip: Clip, _ when: Double, _ offset: Double)
    func click(_ time: Double, _ accent: Bool)
    func cancelScheduled()
}

/// The sound (audio.js): the audio core behind an AVAudioEngine. Routes each track to its
/// instrument, keeps the mixer (volume, pan, mute, solo), the FX and synth settings in the core,
/// and plays the metronome.
final class AudioOut: LooperOut {
    let trackCount: Int
    let registry: Instruments
    private(set) var core: OpaquePointer
    private(set) var sampleRate: Double
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private(set) var running = false

    /// Each track's instrument (a key of the registry).
    private(set) var instruments: [String]
    // Mixer: each track's volume (0-1, 0.8 = unity), mute, solo and stereo position (-1..1).
    var vol: [Double]
    var mute: [Bool]
    var solo: [Bool]
    private(set) var pan: [Double]
    /// Each track's synth (its own settings and its own instance of the plugin).
    private(set) var synth: [SynthSettings]
    private var synthPlugins: [OpaquePointer] = []
    private var sentSynth: [[Float]]
    /// Each track's FX.
    private(set) var fx: [FxSettings]
    private var sentFx: [[Float]]
    /// MIDI tracks send their notes here (set by the app).
    var midiOut: ((_ track: Int, _ note: Int, _ vel: Int, _ at: Double?) -> Void)?
    var midiCancel: (() -> Void)?

    init(trackCount: Int, registry: Instruments) {
        self.trackCount = trackCount
        self.registry = registry
        let hw = engine.outputNode.outputFormat(forBus: 0).sampleRate
        sampleRate = hw > 0 ? hw : 48000
        core = zk_core_create(sampleRate)!
        instruments = Array(repeating: "", count: trackCount)
        vol = Array(repeating: 0.8, count: trackCount)
        mute = Array(repeating: false, count: trackCount)
        solo = Array(repeating: false, count: trackCount)
        pan = Array(repeating: 0, count: trackCount)
        synth = Array(repeating: Presets.shared.synthPreset(0), count: trackCount)
        sentSynth = Array(repeating: [], count: trackCount)
        fx = Array(repeating: Presets.shared.fxPreset(0), count: trackCount)
        sentFx = Array(repeating: [], count: trackCount)
        for t in 0..<trackCount {
            synthPlugins.append(zk_plugin_create(Int32(ZK_PLUGIN_SYNTH.rawValue), sampleRate)!)
            pushSynth(t)
            pushFx(t)
        }
        _ = HostClock.now
        start()
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Log.info("audio configuration changed: restarting")
            self?.restart()
        }
    }

    private func start() {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let core = self.core
        let node = AVAudioSourceNode(format: format) { _, timestamp, frameCount, abl -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            guard buffers.count >= 2, let l = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let ts = timestamp.pointee
            let host = ts.mFlags.contains(.hostTimeValid) ? HostClock.seconds(ts.mHostTime) : HostClock.now
            zk_core_render(core, l, r, Int32(frameCount), host)
            return noErr
        }
        source = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 1
        do {
            try engine.start()
            running = true
            Log.info("audio running at \(Int(sampleRate)) Hz, output \(engine.outputNode.presentationLatency * 1000) ms")
        } catch {
            running = false
            Log.error("audio didn't start: \(error)")
        }
    }

    /// Record what the app plays to a WAV for `seconds` (--capture, for checking the sound remotely).
    func capture(to path: String, seconds: Double, done: @escaping () -> Void) {
        let mixer = engine.mainMixerNode
        let format = mixer.outputFormat(forBus: 0)
        guard let file = try? AVAudioFile(forWriting: URL(fileURLWithPath: path), settings: format.settings) else {
            Log.error("capture: can't write \(path)")
            return done()
        }
        var frames: AVAudioFramePosition = 0
        let want = AVAudioFramePosition(seconds * format.sampleRate)
        var finished = false
        mixer.installTap(onBus: 0, bufferSize: 4096, format: format) { buf, _ in
            if finished { return }
            try? file.write(from: buf)
            frames += AVAudioFramePosition(buf.frameLength)
            if frames >= want {
                finished = true
                DispatchQueue.main.async {
                    mixer.removeTap(onBus: 0)
                    Log.info("captured \(frames) frames to \(path)")
                    done()
                }
            }
        }
    }

    private func restart() {
        engine.stop()
        if let source { engine.detach(source) }
        source = nil
        start()
    }

    // ---- the clock ----------------------------------------------------------------------------

    private var lastNow = 0.0

    /// While a screen frame is drawn: the audio-clock time it will be seen at, so everything on it
    /// is placed for that moment (smooth, whenever the drawing code happens to run).
    var pinnedNow: Double?

    /// The audio-clock time at a host time (the block's frame plus the time since its host time).
    func audioTime(host t: Double) -> Double {
        var frame: UInt64 = 0
        var host = 0.0
        zk_core_clock(core, &frame, &host)
        return host > 0 ? Double(frame) / sampleRate + (t - host) : Double(frame) / sampleRate
    }

    /// Seconds on the core's clock: the latest block's first frame, plus the time since.
    func now() -> Double {
        if let p = pinnedNow { return p }
        var frame: UInt64 = 0
        var host = 0.0
        zk_core_clock(core, &frame, &host)
        var t = Double(frame) / sampleRate
        if host > 0 { t += min(0.1, max(-0.1, HostClock.now - host)) }
        lastNow = max(lastNow, t)
        return lastNow
    }

    /// Host seconds when audio-clock time t is heard (the block's render time plus the output's
    /// latency).
    func hostTime(_ t: Double) -> Double {
        var frame: UInt64 = 0
        var host = 0.0
        zk_core_clock(core, &frame, &host)
        if host == 0 { host = HostClock.now; frame = 0 }
        return host + (t - Double(frame) / sampleRate) + engine.outputNode.presentationLatency
    }
    /// The same as a MIDI timestamp (mach ticks, never in the past).
    func midiTime(_ t: Double) -> UInt64 { HostClock.ticks(max(hostTime(t), HostClock.now)) }

    /// The audio-clock time that was being heard at a host time (what someone playing along heard).
    func heardAt(host: Double) -> Double {
        var frame: UInt64 = 0
        var h = 0.0
        zk_core_clock(core, &frame, &h)
        if h == 0 { return now() }
        return Double(frame) / sampleRate + (host - engine.outputNode.presentationLatency - h)
    }

    private func frame(_ seconds: Double) -> UInt64 { UInt64(max(0, (seconds * sampleRate).rounded())) }

    // ---- commands -------------------------------------------------------------------------------

    @discardableResult
    func send(_ type: ZkCommandType, track: Int = 0, note: Int = 0, a: Int = 0, value: Float = 0,
              frame: UInt64 = 0, frame2: UInt64 = 0, ptr: OpaquePointer? = nil) -> Bool {
        var c = ZkCommand()
        c.type = type.rawValue
        c.track = Int32(track)
        c.note = Int32(note)
        c.a = Int32(a)
        c.value = value
        c.frame = frame
        c.frame2 = frame2
        c.ptr = ptr.map { UnsafeMutableRawPointer($0) }
        let ok = zk_core_send(core, &c)
        if !ok { Log.error("core command queue full") }
        return ok
    }

    /// Events from the core: meters and sample sets it has let go of. Call often (display loop).
    func poll(_ onClock: (ZkEvent) -> Void) {
        var e = ZkEvent()
        while zk_core_poll(core, &e) {
            if e.type == ZK_EVT_CLOCK.rawValue { onClock(e) }
            else if e.type == ZK_EVT_RETIRED.rawValue, let p = e.ptr { zk_samples_destroy(OpaquePointer(p)) }
        }
    }

    func retire(_ samples: OpaquePointer) { send(ZK_CMD_RETIRE_SAMPLES, ptr: samples) }

    // ---- instruments ----------------------------------------------------------------------------

    func def(_ t: Int) -> InstrumentDef? { registry[instruments[t]] }

    func setInstrument(_ t: Int, _ key: String) {
        instruments[t] = key
        registry.load(key)
        sendInstrument(t)
    }

    /// A sampled instrument's release changed: the tracks playing it take it for their next notes.
    func sendRelease(_ key: String) {
        guard let d = registry[key] else { return }
        for t in instruments.indices where instruments[t] == key { send(ZK_CMD_SAMPLER_RELEASE, track: t, value: Float(d.release)) }
    }

    /// Tell the core what track t plays (again, e.g. once its samples have loaded).
    func sendInstrument(_ t: Int) {
        guard let d = def(t) else { send(ZK_CMD_SET_INSTRUMENT, track: t, a: Int(ZK_INST_NONE.rawValue)); return }
        switch d.kind {
        case .sampled:
            send(ZK_CMD_SET_INSTRUMENT, track: t, a: Int(d.samples == nil ? ZK_INST_NONE.rawValue : ZK_INST_SAMPLER.rawValue),
                 value: Float(d.release), ptr: d.samples)
        case .kit:
            send(ZK_CMD_SET_INSTRUMENT, track: t, a: Int(d.samples == nil ? ZK_INST_NONE.rawValue : ZK_INST_KIT.rawValue), ptr: d.samples)
        case .synth:
            send(ZK_CMD_SET_INSTRUMENT, track: t, a: Int(ZK_INST_PLUGIN.rawValue), ptr: synthPlugins[t])
        case .audio:
            send(ZK_CMD_SET_INSTRUMENT, track: t, a: Int(ZK_INST_AUDIO.rawValue))
        case .midi:
            send(ZK_CMD_SET_INSTRUMENT, track: t, a: Int(ZK_INST_NONE.rawValue))
        }
    }

    private func kitNote(_ t: Int, _ note: Int) -> Int { def(t)?.kind == .kit ? KIT[kitPad(note)].note : note }
    private func isMidi(_ t: Int) -> Bool { def(t)?.kind == .midi }

    // ---- the Engine's out -------------------------------------------------------------------------

    func noteOn(_ track: Int, _ note: Int, _ vel: Int) {
        if isMidi(track) { midiOut?(track, note, vel, nil); return }
        send(ZK_CMD_NOTE_ON, track: track, note: kitNote(track, note), value: Float(vel))
    }

    func noteOff(_ track: Int, _ note: Int) {
        if isMidi(track) { midiOut?(track, note, 0, nil); return }
        send(ZK_CMD_NOTE_OFF, track: track, note: kitNote(track, note))
    }

    func playNote(_ track: Int, _ note: Int, _ vel: Int, _ on: Double, _ off: Double) {
        if isMidi(track) {
            midiOut?(track, note, vel, max(on, now()))
            midiOut?(track, note, 0, off)
            return
        }
        send(ZK_CMD_PLAY_NOTE, track: track, note: kitNote(track, note), value: Float(vel), frame: frame(on), frame2: frame(off))
    }

    func playClip(_ track: Int, _ clip: Clip, _ when: Double, _ offset: Double) {
        guard let s = clip.samples else { return }
        send(ZK_CMD_PLAY_CLIP, track: track, frame: frame(when), frame2: frame(offset), ptr: s)
    }

    func click(_ time: Double, _ accent: Bool) { send(ZK_CMD_CLICK, a: accent ? 1 : 0, frame: frame(time)) }

    func cancelScheduled() {
        send(ZK_CMD_CANCEL_SCHEDULED)
        midiCancel?()
    }

    // ---- the mixer ------------------------------------------------------------------------------

    /// A track is heard unless it's muted, or another track is soloed and it isn't.
    func audible(_ t: Int) -> Bool { !mute[t] && (solo[t] || !solo.contains(true)) }

    func mix() {
        for t in 0..<trackCount {
            let v = vol[t]
            send(ZK_CMD_TRACK_GAIN, track: t, value: Float(audible(t) ? v * v / 0.64 : 0))
        }
    }

    func setPan(_ t: Int, _ v: Double) {
        pan[t] = max(-1, min(1, v))
        send(ZK_CMD_TRACK_PAN, track: t, value: Float(pan[t]))
    }

    /// The click's level, 0-1 (a squared curve in the core).
    func setClickLevel(_ level: Double) { send(ZK_CMD_CLICK_LEVEL, value: Float(level)) }
    /// The master filter, 0-1: 0.5 open, low-pass below, high-pass above.
    func setFilter(_ v: Double) { send(ZK_CMD_MASTER_FILTER, value: Float(v)) }
    /// Overall output level, 0-1, the same curve as the track volumes (0.8 = unity).
    func setMasterVolume(_ v: Double) { send(ZK_CMD_MASTER_GAIN, value: Float(v * v / 0.64)) }

    private var bpm = 0.0
    func setTempo(_ bpm: Double) {
        guard bpm != self.bpm else { return }
        self.bpm = bpm
        send(ZK_CMD_TEMPO, value: Float(bpm))
    }

    // ---- synth and FX settings -----------------------------------------------------------------

    func setSynth(_ t: Int, _ s: SynthSettings) {
        synth[t] = s
        pushSynth(t)
    }

    private func pushSynth(_ t: Int) {
        let p = synth[t].params
        for (i, v) in p.enumerated() where sentSynth[t].count != p.count || sentSynth[t][i] != v {
            send(ZK_CMD_PLUGIN_PARAM, a: i, value: v, ptr: synthPlugins[t])
        }
        sentSynth[t] = p
    }

    func setFx(_ t: Int, _ s: FxSettings) {
        fx[t] = s
        pushFx(t)
    }

    private func pushFx(_ t: Int) {
        let p = fx[t].params
        for (i, v) in p.enumerated() where sentFx[t].count != p.count || sentFx[t][i] != v {
            send(ZK_CMD_FX_PARAM, track: t, a: i, value: v)
        }
        sentFx[t] = p
    }
}
