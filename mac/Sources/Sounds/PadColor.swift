import Foundation

/// The colours the Circuit's pads can show, and how each looks on screen. A track's colour is one
/// of these, so the screen and the hardware agree: the code is what the pads are sent, the screen
/// colour is the pad's LED colour softened to the panel's.
///
/// The LED colours are the firmware's own palette (read out of the stock image by running its
/// start-up code in the emulator, circuit/): 0x53 is pure red, 0x4D aqua, and so on. Each code
/// here is the plain one of its family (the firmware's flashing and pulsing copies sit beside it).
enum PadColor {
    static let red = 0x53, orange = 0x45, amber = 0x2B, yellow = 0x2D, lime = 0x29, green = 0x17
    static let aqua = 0x4D, lightBlue = 0x13, blue = 0x09, purple = 0x49, magenta = 0x32, pink = 0x3B
    static let rose = 0x5F, salmon = 0x6A

    /// code: (LED colour, screen colour)
    static let table: [Int: (led: String, screen: String)] = [
        red: ("#ff0000", "#e8605a"),
        orange: ("#ff4e13", "#f07a48"),
        amber: ("#ffaf2f", "#efb45e"),
        yellow: ("#ffff19", "#e3d65a"),
        lime: ("#e7ff9e", "#cde88e"),
        green: ("#00ff00", "#6ad36a"),
        aqua: ("#00ffb5", "#4fd6c0"),
        lightBlue: ("#44ddff", "#7fc4e0"),
        blue: ("#1a47ff", "#5f80f0"),
        purple: ("#9865ff", "#b9a4f0"),
        magenta: ("#c63ac6", "#d874d0"),
        pink: ("#ff4c7b", "#f0708e"),
        rose: ("#ff74be", "#f08cc4"),
        salmon: ("#ff8682", "#f09c92"),
    ]

    static func screen(_ code: Int) -> String { table[code]?.screen ?? "#e9ecf1" }

    // ---- who gets which ----------------------------------------------------------------------

    /// The built-in sampled instruments: each its own.
    static let instruments = ["Grand Piano": amber, "Upright Bass": orange, "Cello": red, "Vibraphone": lightBlue, "Harp": purple]
    /// The built-in kits: spread over the colours instruments don't use, so drum tracks differ.
    static let kits = ["Acoustic": aqua, "DnB": green, "Dubstep": pink, "House": lime, "Jazz": salmon,
                       "Percussion": rose, "Pop": yellow, "Rock": aqua, "Techno": green]
    static let ownKits = [aqua, green, pink, lime, salmon, rose]
    static let ownInstruments = [green, lime, aqua, pink, rose, salmon]

    /// An instrument's pad colour: by kind (audio inputs yellow, MIDI blue, plugins magenta),
    /// the built-in ones by name, your own by their name.
    static func code(kind: InstrumentKind, name: String) -> Int {
        switch kind {
        case .audio: return yellow
        case .midi: return blue
        case .synth: return magenta
        case .kit: return kits[name] ?? pick(name, ownKits)
        case .sampled: return instruments[name] ?? pick(name, ownInstruments)
        }
    }

    private static func pick(_ name: String, _ codes: [Int]) -> Int {
        var h: UInt32 = 17
        for u in name.unicodeScalars { h = h &* 31 &+ UInt32(truncatingIfNeeded: u.value) }
        return codes[Int(h % UInt32(codes.count))]
    }
}
