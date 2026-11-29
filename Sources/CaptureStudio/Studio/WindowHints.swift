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
    /// Whether the picture at 1× (`view`, source px — may exceed the source on
    /// a letterboxed axis) shows at least `maxCoverage` of the source. Then a
    /// window covering that much bounds nothing and is left out; when the
    /// picture is a crop / zoomed fit / framing window much smaller than the
    /// recording, such a window is far bigger than the picture and counts.
    static func showsWholeSource(view: CGSize, sourceSize: CGSize) -> Bool {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return true }
        let shown = Double(min(view.width, sourceSize.width) * min(view.height, sourceSize.height))
        return shown >= maxCoverage * Double(sourceSize.width * sourceSize.height) - 1e-6
    }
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
                      duration: Double,
                      maxCoverage: Double = WindowHints.maxCoverage) -> [WindowSpan] {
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
            let rect = usable(line, display: display, sourceSize: sourceSize, source: source,
                              maxCoverage: maxCoverage)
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
                               source: CGRect, maxCoverage: Double) -> CGRect? {
        guard !line.isNone else { return nil }
        return usableRect(x: line.x, y: line.y, w: line.w, h: line.h,
                          display: display, sourceSize: sourceSize, source: source,
                          maxCoverage: maxCoverage)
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

    /// `spans` with every stretch in `out` removed (a span straddling one is
    /// split around it). Order kept.
    static func cutting(_ spans: [WindowSpan], out: [TimeSpan]) -> [WindowSpan] {
        guard !out.isEmpty else { return spans }
        let holes = out.sorted { $0.begin < $1.begin }
        return spans.flatMap { s -> [WindowSpan] in
            var parts: [WindowSpan] = []
            var t = s.begin
            for h in holes where h.end > t + 1e-9 && h.begin < s.end - 1e-9 {
                if h.begin > t + 1e-9 {
                    parts.append(WindowSpan(begin: t, end: h.begin, rect: s.rect, id: s.id))
                }
                t = max(t, h.end)
            }
            if s.end > t + 1e-9 { parts.append(WindowSpan(begin: t, end: s.end, rect: s.rect, id: s.id)) }
            return parts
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

    // MARK: - Exact playhead window geometry (for canvas overlays & picker)

    /// Exact on-screen window geometry at one instant, in source pixels
    /// (top-left origin), without camera-smoothing drag unions, jitter snapping,
    /// or `maxCoverage` filtering.
    struct ExactWindow: Equatable, Sendable {
        var id: Int
        var rect: CGRect
        var z: Int
        var atPlayhead: Bool
    }

    /// Reconstructs exact raw visible ordinary windows at time `t` (master
    /// timeline) from `sceneEvents` + `pointerLines`, linearly interpolating
    /// active window moves (`dt <= 0.35 s`) so dragged windows align cleanly
    /// with the video frame on screen. Pure — unit-tested.
    static func exactWindows(at t: Double, sceneEvents: [SceneWindowEvent],
                             pointerLines: [WindowLine] = [],
                             display: DisplayInfo, sourceSize: CGSize,
                             duration: Double,
                             layers: ClosedRange<Int> = 0...0) -> [ExactWindow] {
        guard sourceSize.width > 0, sourceSize.height > 0, duration > 0 else { return [] }
        let source = CGRect(origin: .zero, size: sourceSize)
        let clampedT = min(max(t, 0), duration)

        // Build per-window timestamped samples for linear interpolation during moves.
        struct RawSample { var t: Double; var rect: CGRect }
        var samplesByID: [Int: [RawSample]] = [:]

        func toSourceRect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect? {
            usableRect(x: x, y: y, w: w, h: h, display: display, sourceSize: sourceSize,
                       source: source, maxCoverage: .infinity)
        }

        if !sceneEvents.isEmpty {
            let sorted = sceneEvents.sorted { $0.t < $1.t }
            let firstT = sorted.first?.t ?? 0
            let snapToZero = firstT > 0 && firstT <= leadIn
            var active: [Int: (rect: CGRect?, layer: Int)] = [:]
            var order: [Int] = []

            for ev in sorted {
                let et = snapToZero && ev.t <= firstT + 1e-9 ? 0 : ev.t
                if let id = ev.wid, id > 0, (ev.ev == .appear || ev.ev == .move),
                   layers.contains(ev.layer), let r = ev.r, r.count == 4,
                   let rect = toSourceRect(r[0], r[1], r[2], r[3]) {
                    samplesByID[id, default: []].append(RawSample(t: et, rect: rect))
                }
                guard et <= clampedT + 1e-9 else { continue }
                switch ev.ev {
                case .appear:
                    guard let id = ev.wid, id > 0 else { continue }
                    let rect = (layers.contains(ev.layer) && ev.r?.count == 4)
                        ? toSourceRect(ev.r![0], ev.r![1], ev.r![2], ev.r![3]) : nil
                    active[id] = (rect, ev.layer)
                    order.removeAll { $0 == id }
                    let z = ev.z ?? order.count
                    order.insert(id, at: min(max(z, 0), order.count))
                case .move:
                    guard let id = ev.wid, id > 0 else { continue }
                    let rect = (layers.contains(ev.layer) && ev.r?.count == 4)
                        ? toSourceRect(ev.r![0], ev.r![1], ev.r![2], ev.r![3]) : nil
                    active[id] = (rect, ev.layer)
                    if !order.contains(id) { order.append(id) }
                case .disappear:
                    guard let id = ev.wid, id > 0 else { continue }
                    active.removeValue(forKey: id)
                    order.removeAll { $0 == id }
                case .order:
                    if let ord = ev.order { order = ord }
                }
            }

            // Merge 10 Hz pointer-line geometry updates for already-active windows
            // (cuts drag lag in half on legacy 5 Hz scene recordings too).
            for line in pointerLines where !line.isNone && line.id > 0 {
                if let rect = toSourceRect(line.x, line.y, line.w, line.h) {
                    samplesByID[line.id, default: []].append(RawSample(t: line.t, rect: rect))
                }
            }

            func interpolatedRect(id: Int, fallback: CGRect) -> CGRect {
                guard var list = samplesByID[id], !list.isEmpty else { return fallback }
                list.sort { $0.t < $1.t }
                // Find bracketing samples around clampedT.
                var prev: RawSample?
                var next: RawSample?
                for s in list {
                    if s.t <= clampedT + 1e-9 { prev = s }
                    else { next = s; break }
                }
                guard let a = prev else { return fallback }
                if let b = next, b.t > a.t + 1e-6, b.t - a.t <= 0.35, a.rect != b.rect {
                    let f = CGFloat(min(max((clampedT - a.t) / (b.t - a.t), 0), 1))
                    return CGRect(
                        x: a.rect.minX + (b.rect.minX - a.rect.minX) * f,
                        y: a.rect.minY + (b.rect.minY - a.rect.minY) * f,
                        width: a.rect.width + (b.rect.width - a.rect.width) * f,
                        height: a.rect.height + (b.rect.height - a.rect.height) * f
                    ).intersection(source)
                }
                return a.rect
            }

            var out: [ExactWindow] = []
            for (z, id) in order.enumerated() {
                guard let state = active[id], let base = state.rect else { continue }
                let rect = interpolatedRect(id: id, fallback: base)
                guard !rect.isNull, rect.width > 0, rect.height > 0 else { continue }
                out.append(ExactWindow(id: id, rect: rect, z: z, atPlayhead: true))
            }
            return out
        }

        // Legacy fallback: pointer lines only (no scene events).
        let sortedPtr = pointerLines.sorted { $0.t < $1.t }
        var current: WindowLine?
        for line in sortedPtr {
            if line.t <= clampedT + 1e-9 { current = line } else { break }
        }
        guard let line = current, !line.isNone, line.id > 0,
              let rect = toSourceRect(line.x, line.y, line.w, line.h) else { return [] }
        return [ExactWindow(id: line.id, rect: rect, z: 0, atPlayhead: true)]
    }

    /// Windows offered by the on-canvas picker for a block `[span.begin, span.end)`
    /// while viewing frame `t`: every window visible at `t` gets its exact
    /// interpolated rect (`atPlayhead = true`); any other window seen during the
    /// block appears dimmed (`atPlayhead = false`) at its position nearest to `t`.
    static func pickableWindows(at t: Double, inBlock span: (begin: Double, end: Double),
                                sceneEvents: [SceneWindowEvent],
                                pointerLines: [WindowLine] = [],
                                display: DisplayInfo, sourceSize: CGSize,
                                duration: Double) -> [ExactWindow] {
        let nowWindows = exactWindows(at: t, sceneEvents: sceneEvents, pointerLines: pointerLines,
                                      display: display, sourceSize: sourceSize, duration: duration)
        var byID: [Int: ExactWindow] = [:]
        for w in nowWindows { byID[w.id] = w }

        // Add any other windows seen during `[span.begin, span.end)` that aren't
        // currently visible at `t` (drawn dimmed).
        let allSpans: [SceneWindowSpan] = !sceneEvents.isEmpty
            ? sceneSpans(events: sceneEvents, display: display, sourceSize: sourceSize,
                         duration: duration, layers: 0...0, minStable: 0, maxCoverage: .infinity)
            : sceneSpansFromPointer(spans(lines: pointerLines, display: display,
                                          sourceSize: sourceSize, duration: duration))
        let overlapping = allSpans.filter {
            $0.end > span.begin + 1e-9 && $0.begin < span.end - 1e-9 && byID[$0.id] == nil
        }
        var otherByID: [Int: (span: SceneWindowSpan, dist: Double)] = [:]
        for s in overlapping {
            let dist = t < s.begin ? s.begin - t : (t > s.end ? t - s.end : 0)
            if let existing = otherByID[s.id] {
                if dist < existing.dist - 1e-9 { otherByID[s.id] = (s, dist) }
            } else {
                otherByID[s.id] = (s, dist)
            }
        }
        for (id, item) in otherByID {
            byID[id] = ExactWindow(id: id, rect: item.span.rect, z: item.span.z, atPlayhead: false)
        }
        return Array(byID.values)
    }
}
