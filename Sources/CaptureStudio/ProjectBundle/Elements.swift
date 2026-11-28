import Foundation

/// Kind of Accessibility geometry sample recorded in `elements.jsonl`.
enum ElementKind: String, Codable, Equatable, Sendable {
    /// UI control under a mouse click.
    case click
    /// Focused editable text field / area.
    case focus
    /// Text insertion caret bounds inside a focused text element.
    case caret
}

/// One line in `elements.jsonl`. Intentionally carries ONLY timestamp, kind,
/// AX role string, and global screen-point rectangle — compile-time absence of
/// any text, title, label, description, value, or process identifier.
struct ElementLine: Codable, Equatable, Sendable {
    var t: Double
    var k: ElementKind
    var role: String?
    var x: Double
    var y: Double
    var w: Double
    var h: Double
}

/// JSONL encoder/decoder for `elements.jsonl`. Pure — unit-tested.
enum ElementsCodec {
    private static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }

    static func encodeLines(_ lines: [ElementLine]) throws -> Data {
        let enc = makeEncoder()
        var out = Data()
        for line in lines {
            out.append(try enc.encode(line))
            out.append(0x0A)
        }
        return out
    }

    /// Tolerant decode: skips blank or malformed lines so a partial write never
    /// blocks opening a project.
    static func decodeLines(_ data: Data) -> [ElementLine] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        let dec = JSONDecoder()
        var out: [ElementLine] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let d = trimmed.data(using: .utf8),
                  let line = try? dec.decode(ElementLine.self, from: d) else { continue }
            out.append(line)
        }
        return out
    }
}
