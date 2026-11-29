import CoreMIDI
import Foundation

/// CoreMIDI: every input the Mac has (messages arrive on the main queue, with the port's name) and
/// every output (by name, short messages and SysEx, now or at a host time).
final class MIDI {
    struct Port: Equatable { let ref: MIDIEndpointRef; let name: String }

    private(set) var sources: [Port] = []
    private(set) var destinations: [Port] = []
    /// A message from an input: its bytes (one message: status and data, or a whole SysEx), and the
    /// input's name. On the main queue.
    var onMessage: ((_ bytes: [UInt8], _ source: String) -> Void)?
    /// The inputs or outputs changed (a device plugged in or out). On the main queue.
    var onChange: (() -> Void)?

    private var client = MIDIClientRef()
    private var inPort = MIDIPortRef()
    private var outPort = MIDIPortRef()
    private var connected: [MIDIEndpointRef: Int] = [:]   // source -> its index in `names`
    private var names: [String] = []                       // for the read block (indexes into this)
    private let namesLock = NSLock()
    private var sysex: [Int: [UInt8]] = [:]                // a SysEx being put back together, per source

    init() {
        let status = MIDIClientCreateWithBlock("Zerkit" as CFString, &client) { [weak self] _ in
            DispatchQueue.main.async { self?.scan() }
        }
        guard status == noErr else { Log.error("MIDI: no client (\(status))"); return }
        MIDIInputPortCreateWithProtocol(client, "in" as CFString, ._1_0, &inPort) { [weak self] list, refCon in
            self?.receive(list, refCon)
        }
        MIDIOutputPortCreate(client, "out" as CFString, &outPort)
        scan()
    }

    private static func name(_ e: MIDIEndpointRef) -> String {
        var s: Unmanaged<CFString>?
        if MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s) == noErr, let s { return s.takeRetainedValue() as String }
        if MIDIObjectGetStringProperty(e, kMIDIPropertyName, &s) == noErr, let s { return s.takeRetainedValue() as String }
        return "MIDI \(e)"
    }

    /// Look at what's plugged in, and listen to every input.
    func scan() {
        sources = (0..<MIDIGetNumberOfSources()).map { let e = MIDIGetSource($0); return Port(ref: e, name: Self.name(e)) }
        destinations = (0..<MIDIGetNumberOfDestinations()).map { let e = MIDIGetDestination($0); return Port(ref: e, name: Self.name(e)) }
        namesLock.lock()
        for p in sources where connected[p.ref] == nil {
            names.append(p.name)
            let i = names.count - 1
            connected[p.ref] = i
            MIDIPortConnectSource(inPort, p.ref, UnsafeMutableRawPointer(bitPattern: i + 1))
        }
        namesLock.unlock()
        onChange?()
    }

    // ---- input ------------------------------------------------------------------------------------

    private func receive(_ list: UnsafePointer<MIDIEventList>, _ refCon: UnsafeMutableRawPointer?) {
        let index = Int(bitPattern: refCon) - 1
        namesLock.lock()
        let source = index >= 0 && index < names.count ? names[index] : "?"
        namesLock.unlock()
        var messages: [[UInt8]] = []
        for packet in list.unsafeSequence() {
            let count = Int(packet.pointee.wordCount)
            let words: [UInt32] = withUnsafeBytes(of: packet.pointee.words) { Array($0.bindMemory(to: UInt32.self).prefix(count)) }
            var i = 0
            while i < words.count {
                let w = words[i]
                let type = w >> 28
                switch type {
                case 0x2:                                   // MIDI 1.0 channel voice: one word
                    let status = UInt8((w >> 16) & 0xFF), d1 = UInt8((w >> 8) & 0x7F), d2 = UInt8(w & 0x7F)
                    let kind = status & 0xF0
                    messages.append(kind == 0xC0 || kind == 0xD0 ? [status, d1] : [status, d1, d2])
                    i += 1
                case 0x1:                                   // system common / real time: skip
                    i += 1
                case 0x3:                                   // SysEx: two words, up to 6 bytes
                    guard i + 1 < words.count else { i += 2; continue }
                    let w2 = words[i + 1]
                    let st = (w >> 20) & 0xF, n = Int((w >> 16) & 0xF)
                    let all = [UInt8((w >> 8) & 0xFF), UInt8(w & 0xFF), UInt8(w2 >> 24), UInt8((w2 >> 16) & 0xFF), UInt8((w2 >> 8) & 0xFF), UInt8(w2 & 0xFF)]
                    let bytes = Array(all.prefix(min(6, n)))
                    if st == 0 || st == 1 { sysex[index] = [0xF0] }
                    sysex[index, default: [0xF0]] += bytes
                    if st == 0 || st == 3 { messages.append(sysex[index]! + [0xF7]); sysex[index] = nil }
                    i += 2
                default:
                    i += [1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4][Int(type)]
                }
            }
        }
        if messages.isEmpty { return }
        DispatchQueue.main.async { [weak self] in
            for m in messages { self?.onMessage?(m, source) }
        }
    }

    // ---- output -----------------------------------------------------------------------------------

    func destination(_ name: String) -> MIDIEndpointRef? { destinations.first { $0.name == name }?.ref }

    /// Send one message (a short one, or a whole SysEx from F0 to F7), at a host time (0 = now).
    func send(_ bytes: [UInt8], to dest: MIDIEndpointRef, at time: MIDITimeStamp = 0) {
        guard let status = bytes.first else { return }
        var words: [UInt32] = []
        if status == 0xF0 {
            var data = Array(bytes.dropFirst())
            if data.last == 0xF7 { data.removeLast() }
            let chunks = stride(from: 0, to: max(data.count, 1), by: 6).map { Array(data[$0..<min($0 + 6, data.count)]) }
            for (k, c) in chunks.enumerated() {
                let st: UInt32 = chunks.count == 1 ? 0 : k == 0 ? 1 : k == chunks.count - 1 ? 3 : 2
                var b = c + Array(repeating: 0, count: 6 - c.count)
                b = b.map { $0 & 0x7F }
                words.append(0x3000_0000 | st << 20 | UInt32(c.count) << 16 | UInt32(b[0]) << 8 | UInt32(b[1]))
                words.append(UInt32(b[2]) << 24 | UInt32(b[3]) << 16 | UInt32(b[4]) << 8 | UInt32(b[5]))
            }
        } else {
            let d1 = bytes.count > 1 ? UInt32(bytes[1] & 0x7F) : 0, d2 = bytes.count > 2 ? UInt32(bytes[2] & 0x7F) : 0
            words = [0x2000_0000 | UInt32(status) << 16 | d1 << 8 | d2]
        }
        let size = MemoryLayout<MIDIEventList>.size + words.count * 4 + 64
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: MIDIEventList.self, capacity: 1)
        var packet = MIDIEventListInit(list, ._1_0)
        // A SysEx goes as one packet of all its words; anything else as one word.
        words.withUnsafeBufferPointer { w in
            packet = MIDIEventListAdd(list, size, packet, time, w.count, w.baseAddress!)
        }
        MIDISendEventList(outPort, dest, list)
    }

    /// Drop everything scheduled but not yet sent to an output.
    func flush(_ dest: MIDIEndpointRef) { MIDIFlushOutput(dest) }
}
