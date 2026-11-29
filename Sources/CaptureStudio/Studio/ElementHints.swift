import Foundation
import CoreGraphics

/// A UI control clicked during the recording, mapped into source pixels.
struct ClickedControl: Equatable {
    var t: Double
    var rect: CGRect
    var role: String?
}

/// A contiguous stretch of typing where the text caret moved, mapped into
/// source pixels. Carries the focused text field's rect (when known) so Auto
/// Zoom knows whether the field is small (hold still) or large (follow caret).
struct CaretTrack: Equatable {
    var span: TimeSpan
    var field: CGRect?
    var samples: [CursorSample]
}

/// One resolved stretch inside a follow block where the text caret substitutes
/// for the mouse pointer (shared by `AutoZoomTrack` and `ZoomBlockSummary`).
struct ActiveCaretSpan: Equatable {
    var begin: Double
    var end: Double
    /// Time of the last caret movement before holding steady until pointer moves.
    var trackEnd: Double
    var samples: [CursorSample]
}

/// Pure readings of `elements.jsonl` for Auto Zoom. Unit-tested.
enum ElementHints {
    /// Field larger than this fraction of the view on either axis → follow the
    /// text caret instead of holding the field fixed.
    static let largeFieldThreshold = 0.70
    /// Fallback caret-travel threshold when no focus field rect is known.
    static let caretTravelThreshold = 0.35
    /// Pointer movement larger than this fraction of source width hands control
    /// back from a paused caret to the mouse pointer.
    static let pointerWakeFrac = 0.01

    /// Map a global screen-point rect into source pixels (clipped to source).
    static func sourceRect(x: Double, y: Double, w: Double, h: Double,
                           display: DisplayInfo, sourceSize: CGSize) -> CGRect? {
        guard w > 0, h > 0, sourceSize.width > 0, sourceSize.height > 0 else { return nil }
        let p0 = CursorOverlay.sourcePoint(x: x, y: y, display: display, sourceSize: sourceSize)
        let p1 = CursorOverlay.sourcePoint(x: x + w, y: y + h, display: display, sourceSize: sourceSize)
        let raw = CGRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y),
                         width: abs(p1.x - p0.x), height: abs(p1.y - p0.y))
        let clipped = raw.intersection(CGRect(origin: .zero, size: sourceSize))
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return nil }
        return clipped
    }

    /// Clicked UI controls mapped into source pixels, excluding overly wide
    /// containers (`>= 85%` of source area) and top-level window/pane roles.
    static func clickedControls(lines: [ElementLine], display: DisplayInfo,
                                sourceSize: CGSize, duration: Double = .infinity) -> [ClickedControl] {
        let srcBounds = CGRect(origin: .zero, size: sourceSize)
        guard srcBounds.width > 0, srcBounds.height > 0 else { return [] }
        var out: [ClickedControl] = []
        for line in lines where line.k == .click && line.t >= -1e-6 && line.t <= duration + 0.001 {
            guard !ElementFilter.isSecure(role: line.role, subrole: nil),
                  let rect = sourceRect(x: line.x, y: line.y, w: line.w, h: line.h,
                                        display: display, sourceSize: sourceSize)
            else { continue }
            guard ElementFilter.isUsableClickRole(line.role, rect: rect, in: srcBounds)
            else { continue }
            out.append(ClickedControl(t: max(0, line.t), rect: rect, role: line.role))
        }
        return out.sorted { $0.t < $1.t }
    }

    /// Contiguous caret-movement stretches (≥ `minMoves` samples with gaps
    /// ≤ `maxGap`), paired with the focused text field rect active during them.
    /// Excludes caret samples caused purely by dragging or resizing the window
    /// (where the caret's offset inside the focused field did not move).
    static func caretTracks(lines: [ElementLine], display: DisplayInfo, sourceSize: CGSize,
                            duration: Double, maxGap: Double = 1.5,
                            minMoves: Int = 3) -> [CaretTrack] {
        guard sourceSize.width > 0, sourceSize.height > 0, duration > 0 else { return [] }
        let sorted = lines.sorted { $0.t < $1.t }

        // Build focus events in source pixels.
        var focusEvents: [(t: Double, rect: CGRect)] = []
        for line in sorted where line.k == .focus && line.t <= duration + 0.001 {
            guard !ElementFilter.isSecure(role: line.role, subrole: nil),
                  let r = sourceRect(x: line.x, y: line.y, w: line.w, h: line.h,
                                     display: display, sourceSize: sourceSize) else { continue }
            focusEvents.append((max(0, line.t), r))
        }
        func focusAt(_ t: Double, containing p: CGPoint, caretHeight: Double) -> CGRect? {
            // macOS AXBoundsForRange on Retina displays often reports a caret
            // midpoint 6–12 px above the AXTextArea's minY, so allow a generous
            // scale-aware margin. Never look further ahead than 0.02 s (same
            // poll tick) so a 5 Hz focus poll during a window drag doesn't grab
            // the NEXT tick's moved rect, and when a same-tick focus exists, do
            // not fall back to an older pre-drag historical focus rect.
            let margin = max(24.0, caretHeight * 1.5)
            if let sameTick = focusEvents.last(where: { abs($0.t - t) <= 0.02 }) {
                return sameTick.rect.insetBy(dx: -margin, dy: -margin).contains(p)
                    ? sameTick.rect : nil
            }
            if let recent = focusEvents.last(where: { $0.t <= t + 0.02 }),
               recent.rect.insetBy(dx: -margin, dy: -margin).contains(p) {
                return recent.rect
            }
            return nil
        }

        // Collect caret samples paired with their active focus rect and split
        // runs on time gaps, window drags, field switches, or focus nil<->non-nil
        // transitions so drags/field-switches never bridge into false tracks.
        struct CaretEntry {
            var sample: CursorSample
            var focus: CGRect?
            var rel: CGPoint
            var caretHeight: Double
        }
        var runs: [[CaretEntry]] = []
        for line in sorted where line.k == .caret && line.t >= -1e-6 && line.t <= duration + 0.001 {
            guard !ElementFilter.isSecure(role: line.role, subrole: nil) else { continue }
            let w = max(line.w, 1)
            guard line.h > 0 else { continue }
            let top = CursorOverlay.sourcePoint(x: line.x + w / 2, y: line.y,
                                                display: display, sourceSize: sourceSize)
            let bot = CursorOverlay.sourcePoint(x: line.x + w / 2, y: line.y + line.h,
                                                display: display, sourceSize: sourceSize)
            let mid = CGPoint(x: (top.x + bot.x) / 2, y: (top.y + bot.y) / 2)
            guard CGRect(origin: .zero, size: sourceSize).contains(mid) else { continue }
            let caretH = max(1.0, abs(Double(bot.y - top.y)))
            let t = max(0, min(line.t, duration))
            let focus = focusAt(t, containing: mid, caretHeight: caretH)
            let rel = focus.map { CGPoint(x: mid.x - $0.minX, y: mid.y - $0.minY) } ?? mid
            let entry = CaretEntry(
                sample: CursorSample(t: t, p: mid, cursor: "ibeam"),
                focus: focus, rel: rel, caretHeight: caretH)

            if let prev = runs.last?.last {
                let timeOK = entry.sample.t - prev.sample.t <= maxGap + 1e-9
                var sameContext = timeOK && ((entry.focus == nil) == (prev.focus == nil))
                if sameContext, let curF = entry.focus, let prevF = prev.focus {
                    let fieldOriginShift = hypot(Double(curF.minX - prevF.minX),
                                                 Double(curF.minY - prevF.minY))
                    let dragDeadband = max(3.0, max(entry.caretHeight, prev.caretHeight) * 0.15)
                    let relMove = hypot(Double(entry.rel.x - prev.rel.x),
                                        Double(entry.rel.y - prev.rel.y))
                    if fieldOriginShift >= 2.0 {
                        // A moved focus rect is either a window drag (caret's
                        // relative offset inside the field stayed within
                        // dragDeadband), a focus switch to another input, or a
                        // single-column multi-line field growing vertically on
                        // Enter (same minX & width, real caret movement).
                        let sameColumnGrowth = abs(Double(curF.minX - prevF.minX)) < 4.0
                            && abs(Double(curF.width - prevF.width)) < 4.0
                            && abs(Double(curF.height - prevF.height)) >= 2.0
                            && curF.intersects(prevF)
                            && (abs(Double(curF.minY - prevF.minY)) < 4.0
                                || abs(Double(curF.maxY - prevF.maxY)) < 4.0)
                            && relMove >= dragDeadband
                        if !sameColumnGrowth {
                            sameContext = false
                        }
                    } else if abs(Double(curF.width - prevF.width)) >= 4.0 {
                        // Same origin but different field width (e.g. layout/tab switch).
                        sameContext = false
                    }
                }
                if sameContext {
                    runs[runs.count - 1].append(entry)
                } else {
                    runs.append([entry])
                }
            } else {
                runs.append([entry])
            }
        }
        guard !runs.isEmpty else { return [] }

        var out: [CaretTrack] = []
        for run in runs {
            // Count actual caret moves (distinct relative positions >= 1 px apart).
            var moves = 1
            var prev = run[0].rel
            for e in run.dropFirst() {
                if hypot(Double(e.rel.x - prev.x), Double(e.rel.y - prev.y)) >= 1.0 {
                    moves += 1
                    prev = e.rel
                }
            }
            guard moves >= minMoves, let first = run.first, let last = run.last,
                  last.sample.t > first.sample.t else { continue }
            let midEntry = run[run.count / 2]
            let field = midEntry.focus ?? first.focus
            out.append(CaretTrack(span: TimeSpan(begin: first.sample.t, end: last.sample.t),
                                  field: field, samples: run.map(\.sample)))
        }
        return out
    }

    /// Typing stretches derived from caret movement (used when key presses were
    /// not recorded).
    static func typingSpansFromElements(_ tracks: [CaretTrack]) -> [TimeSpan] {
        tracks.map(\.span)
    }

    /// Whether a caret track's focused field is large enough (at `viewSize / scale`)
    /// that the camera should follow the caret instead of holding the field fixed.
    static func shouldFollowCaret(_ track: CaretTrack, viewSize: CGSize, scale: Double) -> Bool {
        guard scale > 0, viewSize.width > 0, viewSize.height > 0 else { return false }
        let viewW = Double(viewSize.width) / scale
        let viewH = Double(viewSize.height) / scale
        if let field = track.field {
            return Double(field.width) > largeFieldThreshold * viewW
                || Double(field.height) > largeFieldThreshold * viewH
        }
        guard let first = track.samples.first else { return false }
        var box = CGRect(origin: first.p, size: .zero)
        for s in track.samples.dropFirst() {
            box = box.union(CGRect(origin: s.p, size: .zero))
        }
        return Double(box.width) > caretTravelThreshold * viewW
            || Double(box.height) > caretTravelThreshold * viewH
    }

    /// Resolves which stretches inside `[blockBegin, blockEnd)` should follow
    /// the text caret, holding the last caret position past `track.span.end`
    /// until the mouse pointer actually moves (`> 1%` source width) or clicks
    /// (preventing whip-back to a parked corner cursor on typing pauses).
    /// Shared by `AutoZoomTrack.appendRun` and `ZoomBlockSummary.story`.
    static func activeCaretSpans(tracks: [CaretTrack], viewSize: CGSize, scale: Double,
                                 cursorSamples: [CursorSample], clickTimes: [Double],
                                 sourceSize: CGSize, blockBegin: Double, blockEnd: Double,
                                 breaks: [Double]) -> [ActiveCaretSpan] {
        guard !tracks.isEmpty, blockEnd > blockBegin + 1e-9,
              sourceSize.width > 0 else { return [] }
        let wakeDist = pointerWakeFrac * Double(sourceSize.width)
        let sortedTracks = tracks.sorted { $0.span.begin < $1.span.begin }
        let sortedClicks = clickTimes.sorted()
        let sortedBreaks = breaks.sorted()

        var out: [ActiveCaretSpan] = []
        for (idx, tr) in sortedTracks.enumerated() {
            guard shouldFollowCaret(tr, viewSize: viewSize, scale: scale) else { continue }
            guard tr.span.begin < blockEnd - 1e-9 else { continue }

            // Compute hold-end past `tr.span.end` (stops at pointer move, click,
            // next caret track, cut discontinuity, or blockEnd).
            var holdEnd = blockEnd
            if idx + 1 < sortedTracks.count {
                holdEnd = min(holdEnd, sortedTracks[idx + 1].span.begin)
            }
            if let cut = sortedBreaks.first(where: { $0 > tr.span.end + 1e-9 }) {
                holdEnd = min(holdEnd, cut)
            }
            if let click = sortedClicks.first(where: { $0 > tr.span.end + 1e-9 }) {
                holdEnd = min(holdEnd, click)
            }
            if let ptrAtEnd = AutoZoomTrack.cursorPoint(
                at: tr.span.end, in: cursorSamples, breaks: sortedBreaks) {
                // Binary search first cursor sample after tr.span.end.
                var lo = 0, hi = cursorSamples.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if cursorSamples[mid].t <= tr.span.end + 1e-9 { lo = mid + 1 } else { hi = mid }
                }
                for s in cursorSamples[lo...] {
                    if s.t >= holdEnd { break }
                    if hypot(Double(s.p.x - ptrAtEnd.x), Double(s.p.y - ptrAtEnd.y)) > wakeDist {
                        holdEnd = min(holdEnd, s.t)
                        break
                    }
                }
            }
            holdEnd = max(tr.span.end, min(holdEnd, blockEnd))
            guard holdEnd > blockBegin + 1e-9 else { continue }

            let begin = max(tr.span.begin, blockBegin)
            if holdEnd > begin + 1e-9 {
                out.append(ActiveCaretSpan(begin: begin, end: holdEnd,
                                           trackEnd: tr.span.end, samples: tr.samples))
            }
        }
        return out
    }

    /// Sample the caret position at `t` inside an `ActiveCaretSpan` (holds last
    /// caret flat during `[trackEnd, end)`).
    static func caretPoint(at t: Double, in span: ActiveCaretSpan) -> CGPoint? {
        guard !span.samples.isEmpty else { return nil }
        if t >= span.trackEnd - 1e-9 { return span.samples.last?.p }
        return AutoZoomTrack.cursorPoint(at: t, in: span.samples, breaks: [])
            ?? span.samples.last?.p
    }

    // MARK: - Cut collapsing

    static func collapsed(_ controls: [ClickedControl], cuts: [Range<Double>]) -> [ClickedControl] {
        guard !cuts.isEmpty else { return controls }
        return controls.compactMap { c in
            TimelineCut.point(c.t, cuts: cuts).map { var n = c; n.t = $0; return n }
        }
    }

    /// Collapse caret tracks onto the cut timeline, splitting a track cleanly
    /// if a cut removes the middle of it so the camera never interpolates across
    /// a cut.
    static func collapsed(_ tracks: [CaretTrack], cuts: [Range<Double>]) -> [CaretTrack] {
        guard !cuts.isEmpty else { return tracks }
        let cutTimes = AutoZoomTrack.collapsedCutTimes(cuts)
        var out: [CaretTrack] = []
        for tr in tracks {
            let mapped: [CursorSample] = tr.samples.compactMap { s in
                TimelineCut.point(s.t, cuts: cuts).map { var c = s; c.t = $0; return c }
            }
            guard !mapped.isEmpty else { continue }
            // Split mapped samples whenever a cut timestamp sits between two samples.
            var chunks: [[CursorSample]] = [[]]
            for s in mapped {
                if let prev = chunks[chunks.count - 1].last,
                   cutTimes.contains(where: { $0 > prev.t + 1e-9 && $0 <= s.t + 1e-9 }) {
                    chunks.append([s])
                } else {
                    chunks[chunks.count - 1].append(s)
                }
            }
            for chunk in chunks {
                guard let first = chunk.first, let last = chunk.last, last.t > first.t else { continue }
                out.append(CaretTrack(span: TimeSpan(begin: first.t, end: last.t),
                                      field: tr.field, samples: chunk))
            }
        }
        return out
    }
}
