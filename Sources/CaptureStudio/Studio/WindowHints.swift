import Foundation
import CoreGraphics

/// The window the pointer was over from `begin` until `end`, in source pixels
/// (top-left origin), clipped to the source.
struct WindowSpan: Equatable {
    var begin: Double
    var end: Double
    var rect: CGRect
    /// The window's number at record time: tells "the same window, moved" from
    /// "another window". 0 = unknown.
    var id: Int = 0
}

/// One on-screen window from the scene log over `[begin, end)`, in source
/// pixels (top-left origin), clipped to the source. Multiple windows can
/// overlap in time; `z` is front-to-back order (0 = frontmost).
struct SceneWindowSpan: Equatable, Sendable {
    var id: Int
    var begin: Double
    var end: Double
    var rect: CGRect
    var z: Int
    var layer: Int = 0
}

/// Readings of `windows.jsonl` that the follow camera acts on. Pure —
/// unit-tested.
enum WindowHints {
    /// A window with less than this much of its own area inside the recorded
    /// picture is mostly somewhere else.
    static let minInside = 0.25
    /// A window covering at least this much of the picture bounds nothing.
    static let maxCoverage = 0.85
    /// Edges that move less than this fraction of the source width are jitter.
    static let jitter = 0.01
    /// A window under the pointer for less than this is passing through, or is
    /// being moved or resized (see `spans`).
    static let minStable = 1.0
    /// A first line this soon after the start applies from the start.
    static let leadIn = 0.5

    /// Stable window spans on the master timeline (`0…duration`), ascending,
    /// not overlapping. Stretches without a usable window are simply absent.
    static func spans(lines: [WindowLine], display: DisplayInfo, sourceSize: CGSize,
                      duration: Double) -> [WindowSpan] {
        guard sourceSize.width > 0, sourceSize.height > 0, duration > 0 else { return [] }
        let source = CGRect(origin: .zero, size: sourceSize)
        let tol = jitter * Double(sourceSize.width)
        let sorted = lines.sorted { $0.t < $1.t }

        // What each line says, until the next one.
        struct Piece { var begin: Double; var end: Double; var id: Int; var rect: CGRect? }
        var pieces: [Piece] = []
        for (i, line) in sorted.enumerated() {
            var begin = line.t
            if i == 0 && begin <= leadIn { begin = 0 }
            let end = i + 1 < sorted.count ? sorted[i + 1].t : duration
            begin = min(max(begin, 0), duration)
            let clippedEnd = min(max(end, 0), duration)
            guard clippedEnd > begin else { continue }
            let rect = usable(line, display: display, sourceSize: sourceSize, source: source)
            // The same window, hardly moved: still the same span.
            if let last = pieces.last, last.id == line.id, abs(last.end - begin) < 1e-9,
               let a = last.rect, let b = rect,
               abs(Double(a.minX - b.minX)) <= tol, abs(Double(a.maxX - b.maxX)) <= tol,
               abs(Double(a.minY - b.minY)) <= tol, abs(Double(a.maxY - b.maxY)) <= tol {
                pieces[pieces.count - 1].end = clippedEnd
                continue
            }
            pieces.append(Piece(begin: begin, end: clippedEnd, id: line.id, rect: rect))
        }
        // A window that stays put is a span of its own. While the same window
        // is being moved or resized its frames come too fast to hold a frame
        // on any one of them: that stretch is one span covering everywhere the
        // window was, so the camera can show the whole motion. A window the
        // pointer only passes over (short, and not the same window before or
        // after) is nothing.
        func touches(_ a: Piece, _ b: Piece) -> Bool {
            a.id == b.id && a.rect != nil && b.rect != nil && abs(a.end - b.begin) < 1e-9
        }
        var out: [WindowSpan] = []
        var i = 0
        while i < pieces.count {
            let p = pieces[i]
            guard var rect = p.rect else { i += 1; continue }
            if p.end - p.begin >= minStable {
                out.append(WindowSpan(begin: p.begin, end: p.end, rect: rect, id: p.id))
                i += 1
                continue
            }
            var j = i
            while j + 1 < pieces.count, touches(pieces[j], pieces[j + 1]),
                  pieces[j + 1].end - pieces[j + 1].begin < minStable, let r = pieces[j + 1].rect {
                rect = rect.union(r)
                j += 1
            }
            let sameBefore = i > 0 && touches(pieces[i - 1], p)
            let sameAfter = j + 1 < pieces.count && touches(pieces[j], pieces[j + 1])
            if pieces[j].end - p.begin >= minStable || sameBefore || sameAfter {
                out.append(WindowSpan(begin: p.begin, end: pieces[j].end, rect: rect, id: p.id))
            }
            i = j + 1
        }
        return out
    }

    /// The line's window in source pixels, or nil when it bounds nothing.
    private static func usable(_ line: WindowLine, display: DisplayInfo, sourceSize: CGSize,
                               source: CGRect) -> CGRect? {
        guard !line.isNone else { return nil }
        return usableRect(x: line.x, y: line.y, w: line.w, h: line.h,
                          display: display, sourceSize: sourceSize, source: source)
    }

    private static func usableRect(x: Double, y: Double, w: Double, h: Double,
                                   display: DisplayInfo, sourceSize: CGSize,
                                   source: CGRect,
                                   maxCoverage: Double = maxCoverage) -> CGRect? {
        guard w > 0, h > 0 else { return nil }
        let a = CursorOverlay.sourcePoint(x: x, y: y, display: display, sourceSize: sourceSize)
        let b = CursorOverlay.sourcePoint(x: x + w, y: y + h, display: display,
                                          sourceSize: sourceSize)
        let full = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
        let clipped = full.intersection(source)
        guard !clipped.isNull, full.width > 0, full.height > 0 else { return nil }
        let area = Double(clipped.width * clipped.height)
        guard area >= minInside * Double(full.width * full.height),
              area < maxCoverage * Double(source.width * source.height) else { return nil }
        return clipped
    }

    /// Reconstructs per-window spans on the master timeline (`0...duration`)
    /// from additive scene events. Z-order-only events update `z` without
    /// splitting a window's geometry span, so steady windows never fragment.
    static func sceneSpans(events: [SceneWindowEvent], display: DisplayInfo, sourceSize: CGSize,
                           duration: Double, layers: ClosedRange<Int> = 0...0,
                           minStable: Double = WindowHints.minStable,
                           maxCoverage: Double = WindowHints.maxCoverage) -> [SceneWindowSpan] {
        guard sourceSize.width > 0, sourceSize.height > 0, duration > 0, !events.isEmpty
        else { return [] }
        let source = CGRect(origin: .zero, size: sourceSize)
        let tol = jitter * Double(sourceSize.width)
        let sorted = events.sorted { $0.t < $1.t }

        struct Piece {
            var begin: Double
            var end: Double
            var rect: CGRect?
            var z: Int
            var layer: Int
        }
        struct Active {
            var begin: Double
            var rect: CGRect?
            var z: Int
            var layer: Int
        }

        var active: [Int: Active] = [:]
        var piecesByID: [Int: [Piece]] = [:]
        var currentOrder: [Int] = []
        let firstT = sorted.first?.t ?? 0
        let snapToZero = firstT > 0 && firstT <= leadIn

        func syncOrder() {
            for (z, id) in currentOrder.enumerated() where active[id] != nil {
                active[id]?.z = z
            }
        }

        func closePiece(id: Int, end: Double) {
            guard let cur = active.removeValue(forKey: id) else { return }
            let b = min(max(cur.begin, 0), duration)
            let e = min(max(end, 0), duration)
            guard e > b else { return }
            var list = piecesByID[id] ?? []
            if let last = list.last, abs(last.end - b) < 1e-9,
               last.layer == cur.layer, let a = last.rect, let r = cur.rect,
               abs(Double(a.minX - r.minX)) <= tol, abs(Double(a.maxX - r.maxX)) <= tol,
               abs(Double(a.minY - r.minY)) <= tol, abs(Double(a.maxY - r.maxY)) <= tol {
                list[list.count - 1].end = e
                list[list.count - 1].z = min(last.z, cur.z)
            } else {
                list.append(Piece(begin: b, end: e, rect: cur.rect, z: cur.z, layer: cur.layer))
            }
            piecesByID[id] = list
        }

        func rectFrom(_ r: [Double]?, layer: Int) -> CGRect? {
            guard layers.contains(layer), let r, r.count == 4 else { return nil }
            return usableRect(x: r[0], y: r[1], w: r[2], h: r[3], display: display,
                              sourceSize: sourceSize, source: source, maxCoverage: maxCoverage)
        }

        for ev in sorted {
            let t = snapToZero && ev.t <= firstT + 1e-9 ? 0 : ev.t
            if t >= duration { break }
            switch ev.ev {
            case .appear:
                guard let id = ev.wid, id > 0 else { continue }
                closePiece(id: id, end: t)
                let z = ev.z ?? currentOrder.count
                let rect = rectFrom(ev.r, layer: ev.layer)
                active[id] = Active(begin: t, rect: rect, z: z, layer: ev.layer)
                currentOrder.removeAll { $0 == id }
                currentOrder.insert(id, at: min(max(z, 0), currentOrder.count))
                syncOrder()
            case .move:
                guard let id = ev.wid, id > 0 else { continue }
                let rect = rectFrom(ev.r, layer: ev.layer)
                let z = currentOrder.firstIndex(of: id) ?? active[id]?.z ?? currentOrder.count
                if let cur = active[id], cur.layer == ev.layer,
                   let a = cur.rect, let b = rect,
                   abs(Double(a.minX - b.minX)) <= tol, abs(Double(a.maxX - b.maxX)) <= tol,
                   abs(Double(a.minY - b.minY)) <= tol, abs(Double(a.maxY - b.maxY)) <= tol {
                    // Within jitter tolerance: keep current span open.
                    continue
                }
                closePiece(id: id, end: t)
                active[id] = Active(begin: t, rect: rect, z: z, layer: ev.layer)
            case .disappear:
                guard let id = ev.wid, id > 0 else { continue }
                closePiece(id: id, end: t)
                currentOrder.removeAll { $0 == id }
                syncOrder()
            case .order:
                guard let ord = ev.order else { continue }
                currentOrder = ord
                // Update z in place without splitting any geometry span.
                syncOrder()
            }
        }
        for id in Array(active.keys) { closePiece(id: id, end: duration) }

        var out: [SceneWindowSpan] = []
        for (id, pieces) in piecesByID {
            func touches(_ a: Piece, _ b: Piece) -> Bool {
                a.rect != nil && b.rect != nil && a.layer == b.layer && abs(a.end - b.begin) < 1e-9
            }
            var i = 0
            while i < pieces.count {
                let p = pieces[i]
                guard var rect = p.rect else { i += 1; continue }
                if p.end - p.begin >= minStable {
                    out.append(SceneWindowSpan(id: id, begin: p.begin, end: p.end,
                                               rect: rect, z: p.z, layer: p.layer))
                    i += 1
                    continue
                }
                var j = i
                var minZ = p.z
                while j + 1 < pieces.count, touches(pieces[j], pieces[j + 1]),
                      pieces[j + 1].end - pieces[j + 1].begin < minStable,
                      let r = pieces[j + 1].rect {
                    rect = rect.union(r)
                    minZ = min(minZ, pieces[j + 1].z)
                    j += 1
                }
                let sameBefore = i > 0 && touches(pieces[i - 1], p)
                let sameAfter = j + 1 < pieces.count && touches(pieces[j], pieces[j + 1])
                if pieces[j].end - p.begin >= minStable || sameBefore || sameAfter {
                    out.append(SceneWindowSpan(id: id, begin: p.begin, end: pieces[j].end,
                                               rect: rect, z: minZ, layer: p.layer))
                }
                i = j + 1
            }
        }
        return out.sorted { ($0.begin, $0.z, $0.id) < ($1.begin, $1.z, $1.id) }
    }

    /// Fallback for recordings made before scene events existed.
    static func sceneSpansFromPointer(_ spans: [WindowSpan]) -> [SceneWindowSpan] {
        spans.compactMap { s in
            guard s.id > 0 else { return nil }
            return SceneWindowSpan(id: s.id, begin: s.begin, end: s.end,
                                   rect: s.rect, z: 0, layer: 0)
        }
    }

    /// Spans mapped onto the cut timeline: one straddling a cut continues
    /// across it, one wholly inside a cut is dropped.
    static func collapsed(_ spans: [WindowSpan], cuts: [Range<Double>]) -> [WindowSpan] {
        guard !cuts.isEmpty else { return spans }
        return spans.compactMap { s in
            TimelineCut.span(begin: s.begin, end: s.end, cuts: cuts)
                .map { WindowSpan(begin: $0.begin, end: $0.end, rect: s.rect, id: s.id) }
        }
    }

    /// Scene window spans mapped onto the cut timeline.
    static func collapsed(_ spans: [SceneWindowSpan], cuts: [Range<Double>]) -> [SceneWindowSpan] {
        guard !cuts.isEmpty else { return spans }
        return spans.compactMap { s in
            TimelineCut.span(begin: s.begin, end: s.end, cuts: cuts)
                .map { SceneWindowSpan(id: s.id, begin: $0.begin, end: $0.end,
                                       rect: s.rect, z: s.z, layer: s.layer) }
        }
    }

    /// The window at `t` (`begin ≤ t < end`), if any. `spans` ascending.
    static func window(at t: Double, in spans: [WindowSpan]) -> CGRect? {
        var lo = 0, hi = spans.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if spans[mid].end <= t { lo = mid + 1 } else { hi = mid }
        }
        guard lo < spans.count, spans[lo].begin <= t else { return nil }
        return spans[lo].rect
    }
}
