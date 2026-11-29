import CoreGraphics
import Foundation

/// While the user types, the frame stays on the text field. A typing burst
/// does not get a block of its own: the follow/auto block around it simply
/// treats the field as where the pointer is, so the shot planner frames it,
/// the window logic keeps the field's window, and the summary can say so.
struct TypingHold: Equatable {
    var begin: Double
    var end: Double
    /// Where to keep the frame, in source pixels (top-left origin).
    var point: CGPoint
    /// The window holding the field (scene window id) and its rect when the
    /// burst began (see `TypingHolds.withWindows`). nil = not known.
    var windowID: Int? = nil
    var anchorRect: CGRect? = nil

    /// The same hold over other times (keeps the point and the window).
    func over(_ begin: Double, _ end: Double) -> TypingHold {
        var h = self
        h.begin = begin
        h.end = end
        return h
    }
}

/// Pure: typing bursts → hold points, and the pointer path the zoom follows.
/// No AVFoundation / AppKit deps — unit-tested.
enum TypingHolds {
    /// A typing burst at least this long holds the frame on the text field.
    static let minLength = 1.0
    /// How far back to look for the click that focused the text field.
    static let clickWindow = 10.0

    /// One hold per typing burst of at least `minLength` (master time): the
    /// centre of the focused field when Accessibility saw it, else the click
    /// that focused it, else the pointer. A field large enough for the track
    /// to follow the text caret still gets a hold — the caret takes priority
    /// in the track, and the hold keeps the window logic on the field.
    static func build(activity: ZoomActivity, cursorSamples: [CursorSample],
                      caretTracks: [CaretTrack], sourceSize: CGSize,
                      minLength: Double = minLength,
                      clickWindow: Double = clickWindow) -> [TypingHold] {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return [] }
        var out: [TypingHold] = []
        for typed in activity.typing where typed.length >= minLength - 1e-9 {
            // The caret track overlapping the burst the most.
            var best: (track: CaretTrack, overlap: Double)?
            for tr in caretTracks
            where tr.span.end >= typed.begin - 0.5 && tr.span.begin <= typed.end + 0.5 {
                let ov = min(tr.span.end, typed.end) - max(tr.span.begin, typed.begin)
                if best == nil || ov > best!.overlap + 1e-9 { best = (tr, ov) }
            }
            let point: CGPoint?
            if let field = best?.track.field {
                point = CGPoint(x: field.midX, y: field.midY)
            } else {
                point = focus(typed, activity: activity, cursorSamples: cursorSamples,
                              window: clickWindow)
            }
            guard let point else { continue }
            out.append(TypingHold(
                begin: typed.begin, end: typed.end,
                point: CGPoint(x: min(max(point.x, 0), sourceSize.width),
                               y: min(max(point.y, 0), sourceSize.height))))
        }
        return out
    }

    /// Where to hold the frame while typing when no field is known: the click
    /// that focused the field if there was one shortly before, else wherever
    /// the pointer was (source px). A drag after that click (moving or resizing
    /// the window) may have carried the field away from where it was clicked,
    /// so the click no longer counts.
    static func focus(_ typed: TimeSpan, activity: ZoomActivity,
                      cursorSamples: [CursorSample], window: Double) -> CGPoint? {
        let click = activity.clicks.last { $0.t <= typed.begin && $0.t >= typed.begin - window }
            .flatMap { c in
                activity.drags.contains { $0.end > c.t + 1e-9 && $0.begin < typed.begin }
                    ? nil : c
            }
        return click?.p ?? CursorOverlay.position(at: typed.begin, in: cursorSamples)?.p
    }

    /// The pointer path auto zoom follows: inside a hold the pointer counts as
    /// sitting on the hold point (samples at the hold's edges keep the moves
    /// in and out crisp). The drawn cursor keeps the raw samples.
    static func followPath(_ samples: [CursorSample], holds: [TypingHold]) -> [CursorSample] {
        pinned(samples, pins: holds)
    }

    /// The pointer path the zoom blocks follow, block by block:
    /// - a follow block with "Text field" ticked sits on the field during
    ///   each typing burst;
    /// - a "Text field" only block (`.field`) sits on the field the whole
    ///   time — the last one typed in, the next one before the first burst.
    ///   Touching `.field` blocks count as one, so a split changes nothing.
    ///   Without any typing in it, it goes with the pointer;
    /// - "Text field" unticked, and fixed spots: the real pointer.
    /// Everything on one timeline (the caller's).
    static func zoomPath(raw: [CursorSample], holds: [TypingHold],
                         blocks: [ZoomBlock]) -> [CursorSample] {
        guard !holds.isEmpty, !raw.isEmpty else { return raw }
        return pinned(raw, pins: pins(holds: holds, blocks: blocks))
    }

    /// Where the blocks keep the pointer on a field (see `zoomPath`):
    /// non-overlapping, ascending. Each pin is a copy of its hold over the
    /// pinned times, so it keeps the hold's window.
    static func pins(holds: [TypingHold], blocks: [ZoomBlock]) -> [TypingHold] {
        guard !holds.isEmpty else { return [] }
        let sortedHolds = holds.sorted { $0.begin < $1.begin }
        let follow = blocks.filter { ($0.mode ?? .follow) == .follow && $0.end > $0.begin }
            .sorted { $0.begin < $1.begin }
        func overlapping(_ a: Double, _ b: Double) -> [TypingHold] {
            sortedHolds.compactMap { h in
                let lo = max(h.begin, a), hi = min(h.end, b)
                return hi > lo + 1e-9 ? h.over(lo, hi) : nil
            }
        }
        var pins: [TypingHold] = []
        var i = 0
        while i < follow.count {
            let b = follow[i]
            guard b.effectiveShow == .field else {
                if b.effectiveFollowsTyping { pins += overlapping(b.begin, b.end) }
                i += 1
                continue
            }
            // A run of touching "Text field" only blocks.
            var j = i
            while j + 1 < follow.count, follow[j + 1].effectiveShow == .field,
                  abs(follow[j + 1].begin - follow[j].end) < 1e-6 { j += 1 }
            let r0 = b.begin, r1 = follow[j].end
            let inRun = overlapping(r0, r1)
            for (k, h) in inRun.enumerated() {
                let a = k == 0 ? r0 : h.begin
                let e = k + 1 < inRun.count ? inRun[k + 1].begin : r1
                if e > a + 1e-9 { pins.append(h.over(a, e)) }
            }
            i = j + 1
        }
        return pins.sorted { $0.begin < $1.begin }
    }

    /// Each hold with the window holding its field: the frontmost window at
    /// the burst's start (real z order, moving rects interpolated) that
    /// contains the hold point (master time). None → no window.
    static func withWindows(_ holds: [TypingHold], sceneEvents: [SceneWindowEvent],
                            pointerLines: [WindowLine], display: DisplayInfo,
                            sourceSize: CGSize, duration: Double) -> [TypingHold] {
        guard !sceneEvents.isEmpty || !pointerLines.isEmpty else { return holds }
        return holds.map { h in
            let wins = WindowHints.exactWindows(
                at: h.begin, sceneEvents: sceneEvents, pointerLines: pointerLines,
                display: display, sourceSize: sourceSize, duration: duration)
            var out = h
            if let w = wins.sorted(by: { $0.z < $1.z }).first(where: { $0.rect.contains(h.point) }) {
                out.windowID = w.id
                out.anchorRect = w.rect
            } else {
                out.windowID = nil
                out.anchorRect = nil
            }
            return out
        }
    }

    /// `samples` with the pointer on each pin's point over the pin's span
    /// (non-overlapping pins). A pin needs no raw sample inside it.
    static func pinned(_ samples: [CursorSample], pins: [TypingHold]) -> [CursorSample] {
        guard !pins.isEmpty, !samples.isEmpty else { return samples }
        let sorted = pins.sorted { $0.begin < $1.begin }
        var out: [CursorSample] = []
        out.reserveCapacity(samples.count + 2 * sorted.count)
        var h = 0
        for s in samples {
            while h < sorted.count, sorted[h].end <= s.t { h += 1 }
            if h < sorted.count, sorted[h].begin <= s.t { continue }   // inside a pin
            out.append(s)
        }
        for pin in sorted {
            let name = (samples.last { $0.t <= pin.begin } ?? samples[0]).cursor
            out.append(CursorSample(t: pin.begin, p: pin.point, cursor: name))
            // Hold until its end, then the real pointer again.
            out.append(CursorSample(t: max(pin.begin, pin.end - 1e-3), p: pin.point,
                                    cursor: name))
        }
        return out.sorted { $0.t < $1.t }
    }

    /// Holds on the cut timeline; a hold wholly cut away is dropped.
    static func collapsed(_ holds: [TypingHold], cuts: [Range<Double>]) -> [TypingHold] {
        guard !cuts.isEmpty else { return holds }
        return holds.compactMap { h in
            TimelineCut.span(begin: h.begin, end: h.end, cuts: cuts).map { h.over($0.begin, $0.end) }
        }
    }
}

extension AutoZoomConfig {
    /// The pointer path the blocks follow and the config to frame it with —
    /// the one entry for the track, the summary and the inspector level.
    /// While a block keeps the frame on a text field the pointer counts as on
    /// the field, and "the window" is the field's window (not the one under
    /// the pointer): it bounds and sizes the frame there (`fieldSpans`). A
    /// dragged window carries the field with it. Everything on one timeline.
    func following(blocks: [ZoomBlock], raw: [CursorSample],
                   sourceSize: CGSize) -> (cursor: [CursorSample], config: AutoZoomConfig) {
        guard !typingHolds.isEmpty, !raw.isEmpty else { return (raw, self) }
        let pins = TypingHolds.pins(holds: typingHolds, blocks: blocks)
        guard !pins.isEmpty else { return (raw, self) }
        let tol = CGFloat(WindowHints.jitter) * sourceSize.width
        let sourceArea = Double(sourceSize.width * sourceSize.height)
        let wholeShown = viewSize.map {
            WindowHints.showsWholeSource(view: $0, sourceSize: sourceSize)
        } ?? true
        func bounds(_ r: CGRect) -> Bool {
            !(wholeShown && Double(r.width * r.height) >= WindowHints.maxCoverage * sourceArea - 1e-6)
        }
        var points: [TypingHold] = []
        var fieldWindows: [WindowSpan] = []
        var replaced: [TimeSpan] = []
        for pin in pins {
            guard let id = pin.windowID, let anchor = pin.anchorRect else {
                points.append(pin)
                continue
            }
            let spans = sceneWindows
                .filter { $0.id == id && $0.end > pin.begin + 1e-9 && $0.begin < pin.end - 1e-9 }
                .sorted { $0.begin < $1.begin }
            guard !spans.isEmpty else { points.append(pin); continue }
            replaced.append(TimeSpan(begin: pin.begin, end: pin.end))
            var t = pin.begin
            var offset = CGSize.zero
            func at(_ off: CGSize) -> CGPoint {
                CGPoint(x: pin.point.x + off.width, y: pin.point.y + off.height)
            }
            for s in spans {
                let a = max(s.begin, t), b = min(s.end, pin.end)
                guard b > a + 1e-9 else { continue }
                if a > t + 1e-9 { points.append(pin.over(t, a).moved(to: at(offset))) }
                // The same size: the window moved, and the field with it. A
                // union of a drag's positions is not a position.
                if abs(s.rect.width - anchor.width) <= tol, abs(s.rect.height - anchor.height) <= tol {
                    offset = CGSize(width: s.rect.minX - anchor.minX, height: s.rect.minY - anchor.minY)
                }
                let p = at(offset)
                let clamped = CGPoint(x: min(max(p.x, s.rect.minX), s.rect.maxX),
                                      y: min(max(p.y, s.rect.minY), s.rect.maxY))
                points.append(pin.over(a, b).moved(to: clamped))
                if bounds(s.rect) {
                    fieldWindows.append(WindowSpan(begin: a, end: b, rect: s.rect, id: id))
                }
                t = b
            }
            if pin.end > t + 1e-9 { points.append(pin.over(t, pin.end).moved(to: at(offset))) }
        }
        var c = self
        c.windows = WindowHints.cutting(windows, out: replaced) + fieldWindows
        c.windows.sort { $0.begin < $1.begin }
        c.fieldSpans = fieldWindows.map { TimeSpan(begin: $0.begin, end: $0.end) }
        return (TypingHolds.pinned(raw, pins: points), c)
    }
}

private extension TypingHold {
    func moved(to p: CGPoint) -> TypingHold { var h = self; h.point = p; return h }
}
