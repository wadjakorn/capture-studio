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
        guard !holds.isEmpty, !samples.isEmpty else { return samples }
        let sorted = holds.sorted { $0.begin < $1.begin }
        var out: [CursorSample] = []
        out.reserveCapacity(samples.count + 2 * sorted.count)
        var h = 0
        var i = 0
        while i < samples.count {
            let s = samples[i]
            while h < sorted.count, sorted[h].end <= s.t { h += 1 }
            guard h < sorted.count, sorted[h].begin <= s.t else {
                out.append(s); i += 1; continue
            }
            let hold = sorted[h]
            let name = s.cursor
            out.append(CursorSample(t: hold.begin, p: hold.point, cursor: name))
            while i < samples.count, samples[i].t < hold.end { i += 1 }
            // Hold until its end, then the real pointer again.
            out.append(CursorSample(t: max(hold.begin, hold.end - 1e-3), p: hold.point,
                                    cursor: name))
            h += 1
        }
        // Keep time order even if a hold began before an earlier sample.
        return out.sorted { $0.t < $1.t }
    }

    /// Holds on the cut timeline; a hold wholly cut away is dropped.
    static func collapsed(_ holds: [TypingHold], cuts: [Range<Double>]) -> [TypingHold] {
        guard !cuts.isEmpty else { return holds }
        return holds.compactMap { h in
            TimelineCut.span(begin: h.begin, end: h.end, cuts: cuts).map {
                TypingHold(begin: $0.begin, end: $0.end, point: h.point)
            }
        }
    }
}
