import AudioToolbox
import CoreAudio
import Foundation
import ZerkitCore

/// The Mac's audio inputs (an instrument's USB audio, an interface, the built-in mic), and capturing
/// one into a rolling history (audioin.js). Each open input has its own AUHAL unit, so any input
/// works whatever the output is.
enum AudioInputs {
    struct Device { let id: AudioDeviceID; let name: String; let channels: Int }

    static func devices() -> [Device] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            let ch = inputChannels(id)
            return ch > 0 ? Device(id: id, name: name(id), channels: ch) : nil
        }
    }

    static func names() -> [String] { devices().map(\.name) }

    static func name(_ id: AudioDeviceID) -> String {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr, let n = name else { return "Audio input \(id)" }
        return n.takeRetainedValue() as String
    }

    static func inputChannels(_ id: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// The device's input latency in frames: its own, its safety offset and its streams'.
    static func inputLatency(_ id: AudioDeviceID) -> UInt32 {
        func get(_ sel: AudioObjectPropertySelector) -> UInt32 {
            var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var v: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr ? v : 0
        }
        return get(kAudioDevicePropertyLatency) + get(kAudioDevicePropertySafetyOffset)
    }
}

/// What the input callback needs, in plain memory (no Swift objects on the audio thread).
private struct CaptureContext {
    var unit: AudioUnit?
    var capture: OpaquePointer?
    var list: UnsafeMutableAudioBufferListPointer
    var maxFrames: UInt32
}

private let inputCallback: AURenderCallback = { refCon, flags, ts, bus, frames, _ in
    let ctx = refCon.assumingMemoryBound(to: CaptureContext.self)
    guard let unit = ctx.pointee.unit, frames <= ctx.pointee.maxFrames else { return noErr }
    let list = ctx.pointee.list
    for i in 0..<list.count { list[i].mDataByteSize = frames * 4 }
    let status = AudioUnitRender(unit, flags, ts, bus, frames, list.unsafeMutablePointer)
    if status != noErr { return status }
    let l = list[0].mData?.assumingMemoryBound(to: Float.self)
    let r = list.count > 1 ? list[1].mData?.assumingMemoryBound(to: Float.self) : nil
    let host = ts.pointee.mFlags.contains(.hostTimeValid) ? HostClock.seconds(ts.pointee.mHostTime) : HostClock.now
    zk_capture_write(ctx.pointee.capture, l, r, Int32(frames), host)
    return noErr
}

/// One open input, captured continuously into its history (120 s).
final class AudioInput {
    static let keep = 120.0
    let device: AudioInputs.Device
    private(set) var capture: OpaquePointer?
    private var unit: AudioUnit?
    private var ctx: UnsafeMutablePointer<CaptureContext>?
    private(set) var sampleRate = 48000.0
    /// Seconds from a sound reaching the input to its frame's timestamp.
    private(set) var latency = 0.0

    init?(device: AudioInputs.Device) {
        self.device = device
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let comp = AudioComponentFindNext(nil, &desc) else { return nil }
        var u: AudioUnit?
        guard AudioComponentInstanceNew(comp, &u) == noErr, let unit = u else { return nil }
        self.unit = unit
        var one: UInt32 = 1, zero: UInt32 = 0
        let u32 = UInt32(MemoryLayout<UInt32>.size)
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &one, u32)
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &zero, u32)
        var dev = device.id
        guard AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr else {
            Log.error("audio input \(device.name): can't use the device")
            return nil
        }
        // The device's own format, then ours: float, separate channels, at its rate.
        var hw = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hw, &size)
        sampleRate = hw.mSampleRate > 0 ? hw.mSampleRate : 48000
        let channels = UInt32(min(2, max(1, Int(hw.mChannelsPerFrame))))
        var fmt = AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                                              mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                                              mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
        AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &fmt, size)
        latency = Double(AudioInputs.inputLatency(device.id)) / sampleRate

        guard let cap = zk_capture_create(sampleRate, Self.keep) else { return nil }
        capture = cap
        let maxFrames: UInt32 = 8192
        let list = AudioBufferList.allocate(maximumBuffers: Int(channels))
        for i in 0..<Int(channels) {
            list[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: maxFrames * 4, mData: UnsafeMutableRawPointer.allocate(byteCount: Int(maxFrames) * 4, alignment: 16))
        }
        let c = UnsafeMutablePointer<CaptureContext>.allocate(capacity: 1)
        c.initialize(to: CaptureContext(unit: unit, capture: cap, list: list, maxFrames: maxFrames))
        ctx = c
        var cb = AURenderCallbackStruct(inputProc: inputCallback, inputProcRefCon: UnsafeMutableRawPointer(c))
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &cb, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
        var maxSlice = maxFrames
        AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxSlice, u32)
        guard AudioUnitInitialize(unit) == noErr, AudioOutputUnitStart(unit) == noErr else {
            Log.error("audio input \(device.name): didn't start (is the microphone allowed?)")
            return nil
        }
        Log.info("audio input \(device.name): \(channels) ch at \(Int(sampleRate)) Hz, latency \(Int(latency * 1000)) ms")
    }

    deinit {
        if let unit { AudioOutputUnitStop(unit); AudioUnitUninitialize(unit); AudioComponentInstanceDispose(unit) }
        if let ctx {
            for i in 0..<ctx.pointee.list.count { ctx.pointee.list[i].mData?.deallocate() }
            free(ctx.pointee.list.unsafeMutablePointer)
            ctx.deallocate()
        }
        if let capture { zk_capture_destroy(capture) }
    }

    /// Frames [from, from + n) of the history: the audio, and whether all of it was there yet.
    func read(from: Int64, frames n: Int) -> (left: [Float], right: [Float], complete: Bool) {
        var l = [Float](repeating: 0, count: n), r = [Float](repeating: 0, count: n)
        let got = l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in zk_capture_read(capture, from, Int64(n), lp.baseAddress, rp.baseAddress) } }
        return (l, r, from + Int64(n) <= zk_capture_written(capture) && got > 0)
    }
}
