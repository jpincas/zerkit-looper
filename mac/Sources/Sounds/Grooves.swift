import Foundation

/// The drum grooves (a kit's page), from the browser version's grooves-data.js
/// (tools/build_grooves.py): a row of eight of each kind, each with its tempo, swing, kit and fill.
struct Groove {
    let name: String
    let row: Int
    let bpm: Double
    let swing: Double
    let kit: String
    let bars: Int
    let notes: [(Double, Int, Int)]   // beat, GM drum note, velocity
    let fill: [(Double, Int, Int)]

    static let kindCodes = [PadColor.amber, PadColor.yellow, PadColor.purple, PadColor.blue]   // on the Circuit's pads
    static let kindColors = kindCodes.map(PadColor.screen)                                      // the same on screen

    /// A kit's grooves (indexes into all): those made for it, or every groove for a kit with none.
    static func forKit(_ kit: String) -> [Int] {
        let mine = all.indices.filter { all[$0].kit == kit }
        return mine.isEmpty ? Array(all.indices) : mine
    }

    static let all: [Groove] = {
        guard let url = Bundle.main.url(forResource: "grooves-data", withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8),
              let start = text.range(of: "export default")?.upperBound else { return [] }
        var body = String(text[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasSuffix(";") { body.removeLast() }
        guard let data = body.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            Log.error("grooves-data.js: couldn't read it")
            return []
        }
        func notes(_ any: Any?) -> [(Double, Int, Int)] {
            (any as? [[Double]] ?? []).compactMap { $0.count >= 3 ? ($0[0], Int($0[1]), Int($0[2])) : nil }
        }
        return list.map { g in
            Groove(name: g["name"] as? String ?? "", row: g["row"] as? Int ?? 0, bpm: g["bpm"] as? Double ?? 120,
                   swing: g["swing"] as? Double ?? 50, kit: g["kit"] as? String ?? "", bars: g["bars"] as? Int ?? 1,
                   notes: notes(g["notes"]), fill: notes(g["fill"]))
        }
    }()
}
