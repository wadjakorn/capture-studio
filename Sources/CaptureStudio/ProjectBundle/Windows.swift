import Foundation

/// One line of windows.jsonl: from `t` on, this is the window under the
/// pointer. `t` is seconds relative to the screen track's sessionStartHostTime;
/// the frame is in global screen points, top-left origin — the same space as
/// events.jsonl, so `DisplayInfo` maps it into video pixels. `id == 0` with a
/// zero size means "no window".
///
/// Deliberately nothing else: no title, no owning app.
struct WindowLine: Codable, Equatable, Sendable {
    var t: Double
    var id: Int
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    static func none(t: Double) -> WindowLine {
        WindowLine(t: t, id: 0, x: 0, y: 0, w: 0, h: 0)
    }

    var isNone: Bool { id == 0 || w <= 0 || h <= 0 }
}

/// Additive scene-level event in `windows.jsonl`: appear / move / disappear /
/// z-order change of any ordinary or panel window touching the captured area.
/// Uses keys (`ev`, `wid`, `r`, `order`) that do not collide with `WindowLine`,
/// so legacy decoders skip these lines safely via `try?`. Deliberately carries
/// no window title and no owning app.
struct SceneWindowEvent: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable {
        case appear = "a"
        case move = "m"
        case disappear = "d"
        case order = "z"
    }

    var t: Double
    var ev: Kind
    /// Window number for `.appear`, `.move`, `.disappear`.
    var wid: Int?
    /// Front-to-back index (0 = frontmost) on `.appear`.
    var z: Int?
    /// Frame `[x, y, w, h]` in global screen points (top-left origin) on `.appear` / `.move`.
    var r: [Double]?
    /// Window layer when non-zero (omitted for ordinary layer-0 windows).
    var l: Int?
    /// Front-to-back tracked window IDs on `.order`.
    var order: [Int]?

    var layer: Int { l ?? 0 }

    static func appear(t: Double, wid: Int, z: Int, x: Double, y: Double, w: Double, h: Double,
                       layer: Int = 0) -> SceneWindowEvent {
        SceneWindowEvent(t: t, ev: .appear, wid: wid, z: z, r: [x, y, w, h],
                         l: layer == 0 ? nil : layer, order: nil)
    }

    static func move(t: Double, wid: Int, x: Double, y: Double, w: Double, h: Double,
                     layer: Int = 0) -> SceneWindowEvent {
        SceneWindowEvent(t: t, ev: .move, wid: wid, z: nil, r: [x, y, w, h],
                         l: layer == 0 ? nil : layer, order: nil)
    }

    static func disappear(t: Double, wid: Int) -> SceneWindowEvent {
        SceneWindowEvent(t: t, ev: .disappear, wid: wid, z: nil, r: nil, l: nil, order: nil)
    }

    static func order(t: Double, order: [Int]) -> SceneWindowEvent {
        SceneWindowEvent(t: t, ev: .order, wid: nil, z: nil, r: nil, l: nil, order: order)
    }
}

enum WindowsCodec {
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    static func encodeLines(_ lines: [WindowLine]) throws -> Data {
        var data = Data()
        for line in lines {
            data.append(try encoder.encode(line))
            data.append(0x0A) // \n
        }
        return data
    }

    /// Encodes both pointer-window lines and scene events into one `windows.jsonl`
    /// stream, merged in ascending time order (pointer lines first on ties).
    static func encodeAll(pointer: [WindowLine], scene: [SceneWindowEvent]) throws -> Data {
        var data = Data()
        var pi = 0, si = 0
        while pi < pointer.count || si < scene.count {
            let takePointer: Bool
            if pi < pointer.count && si < scene.count {
                takePointer = pointer[pi].t <= scene[si].t
            } else {
                takePointer = pi < pointer.count
            }
            if takePointer {
                data.append(try encoder.encode(pointer[pi]))
                pi += 1
            } else {
                data.append(try encoder.encode(scene[si]))
                si += 1
            }
            data.append(0x0A)
        }
        return data
    }

    /// Malformed or scene-event lines are skipped: the file is optional, best-effort data.
    static func decodeLines(_ data: Data) -> [WindowLine] {
        data.split(separator: 0x0A)
            .compactMap { try? decoder.decode(WindowLine.self, from: $0) }
    }

    /// Decodes both pointer-window lines and scene events in one pass.
    static func decodeAll(_ data: Data) -> (pointer: [WindowLine], scene: [SceneWindowEvent]) {
        var pointer: [WindowLine] = []
        var scene: [SceneWindowEvent] = []
        for raw in data.split(separator: 0x0A) {
            if let s = try? decoder.decode(SceneWindowEvent.self, from: raw) {
                scene.append(s)
            } else if let p = try? decoder.decode(WindowLine.self, from: raw) {
                pointer.append(p)
            }
        }
        return (pointer, scene)
    }
}
