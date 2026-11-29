import AppKit
import Foundation

/// Dev or release: picks the log and settings, so Dev never touches Jon's installed app.
enum Flavor {
    static let isDev = (Bundle.main.object(forInfoDictionaryKey: "ZerkitFlavor") as? String) != "release"
    static let commit = Bundle.main.object(forInfoDictionaryKey: "ZerkitCommit") as? String ?? "unknown"
    static let logName = isDev ? "Zerkit-Dev" : "Zerkit"
}

/// Launch arguments, as --key=value or --key value.
///   --snapshot=<png>       save a PNG of the window once it's drawn
///   --quit                 quit after the snapshot
///   --snapshot-delay=<s>   wait this long first (default 1.5)
///   --page=<name>          open on a page (fx, synth, kits, presets...), for snapshots
///   --track=<1-8>          select a track
///   --demo                 record a few loops first (for snapshots)
enum LaunchOptions {
    static let args = CommandLine.arguments

    static func value(_ key: String) -> String? {
        for (i, a) in args.enumerated() {
            if a.hasPrefix(key + "=") { return String(a.dropFirst(key.count + 1)) }
            if a == key, i + 1 < args.count, !args[i + 1].hasPrefix("--") { return args[i + 1] }
        }
        return nil
    }
    static func flag(_ key: String) -> Bool { args.contains(key) }
}

enum Log {
    private static let queue = DispatchQueue(label: "log")
    private static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(Flavor.logName).log")
    }()
    private static let handle: FileHandle? = {
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let h = try? FileHandle(forWritingTo: url)
        h?.seekToEndOfFile()
        return h
    }()
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func info(_ s: String) { write("     \(s)") }
    static func error(_ s: String) { write("ERROR \(s)") }
    private static func write(_ s: String) {
        let line = "\(stamp.string(from: Date())) \(s)\n"
        queue.async { handle?.write(line.data(using: .utf8)!) }
        if Flavor.isDev { FileHandle.standardError.write(line.data(using: .utf8)!) }
    }
}

/// Saves a picture of the window once it's drawn, so the app can be checked over SSH without
/// Screen Recording permission. SwiftUI renders the window's view itself (ImageRenderer), so it
/// works with the Mac's screen locked too.
enum Snapshotter {
    static func run(render: @escaping () -> CGImage?, to path: String, quit: Bool) {
        let wait = Double(LaunchOptions.value("--snapshot-delay") ?? "") ?? 1.5
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            defer { if quit { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) } } }
            guard let cg = render(), let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                Log.error("snapshot failed")
                return
            }
            try? png.write(to: URL(fileURLWithPath: path))
            Log.info("snapshot saved to \(path) (\(cg.width) x \(cg.height))")
        }
    }
}

/// Monotonic seconds (mach time), the clock the audio callbacks stamp their buffers with.
enum HostClock {
    private static let timebase: mach_timebase_info_data_t = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return t
    }()
    static func seconds(_ machTime: UInt64) -> Double {
        Double(machTime) * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }
    static var now: Double { seconds(mach_absolute_time()) }
    static func ticks(_ seconds: Double) -> UInt64 { UInt64(seconds * 1e9 * Double(timebase.denom) / Double(timebase.numer)) }
}
