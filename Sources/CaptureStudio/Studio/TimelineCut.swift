import Foundation

/// Pure math for collapsing hidden ("cut") ranges out of the timeline for export.
/// The visible timeline is the full clip with the `cuts` removed and everything
/// after each cut shifted left. The whole mapping is one monotonic function
/// `map(t) = t - hiddenBefore(t)`:
///  - a point inside a cut maps to the cut's (collapsed) start;
///  - a block spanning a cut shrinks by the cut's width (it continues across the
///    removed region);
///  - a block straddling a cut boundary clamps to that boundary;
///  - a block wholly inside a cut collapses to zero width → dropped.
/// `cuts` are `[begin, end)` in timeline seconds (use `TimelineSegments.cutRanges`);
/// they are assumed non-overlapping and sorted. No AVFoundation — unit-tested.
enum TimelineCut {
    /// Total hidden time strictly before `t`.
    static func hiddenBefore(_ t: Double, cuts: [Range<Double>]) -> Double {
        cuts.reduce(0) { $0 + max(0, min(t, $1.upperBound) - $1.lowerBound) }
    }

    /// Map a timeline time onto the collapsed (cuts-removed) timeline.
    static func map(_ t: Double, cuts: [Range<Double>]) -> Double {
        t - hiddenBefore(t, cuts: cuts)
    }

    /// Inverse of `map`: a collapsed (player) time → the timeline time. A collapsed
    /// time that lands exactly on a removed cut resolves to the cut's END (the next
    /// visible instant), so as playback crosses a cut the timeline playhead hops
    /// over it. Used to drive the timeline playhead from the collapsed player clock.
    static func unmap(_ c: Double, cuts: [Range<Double>]) -> Double {
        var t = c
        for cut in cuts.sorted(by: { $0.lowerBound < $1.lowerBound }) where t >= cut.lowerBound - 1e-9 {
            t += cut.upperBound - cut.lowerBound
        }
        return t
    }

    /// Collapsed duration of a `duration`-long timeline with `cuts` removed.
    static func remainingDuration(_ duration: Double, cuts: [Range<Double>]) -> Double {
        map(duration, cuts: cuts)
    }

    /// Whether `t` falls inside a cut (removed) region.
    static func isCut(_ t: Double, cuts: [Range<Double>]) -> Bool {
        cuts.contains { $0.lowerBound <= t && t < $0.upperBound }
    }

    /// Collapse a block's `[begin, end]` onto the visible timeline. Returns nil when
    /// the block is wholly inside a cut (positive width that collapses to zero) —
    /// the caller drops it. A genuine zero-width marker (begin == end) not inside a
    /// cut is preserved.
    static func span(begin: Double, end: Double, cuts: [Range<Double>]) -> (begin: Double, end: Double)? {
        let b = map(begin, cuts: cuts)
        let e = map(end, cuts: cuts)
        if end > begin && e - b < 1e-9 { return nil }   // fully inside a cut
        return (b, e)
    }

    /// Collapse an instantaneous sample time (cursor/click). Returns nil when the
    /// sample sits inside a cut (it's removed).
    static func point(_ t: Double, cuts: [Range<Double>]) -> Double? {
        isCut(t, cuts: cuts) ? nil : map(t, cuts: cuts)
    }

    /// The visible (non-cut) `[start, end)` ranges partitioning `[0, duration]`
    /// after removing `cuts`, sorted ascending.
    static func visibleRanges(duration: Double, cuts: [Range<Double>]) -> [Range<Double>] {
        let dur = max(0, duration)
        guard dur > 0 else { return [] }
        var visible: [Range<Double>] = []
        var cursor = 0.0
        for cut in cuts.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let lo = min(max(cut.lowerBound, cursor), dur)
            let hi = min(max(cut.upperBound, lo), dur)
            if lo > cursor + 1e-9 {
                visible.append(cursor ..< lo)
            }
            cursor = max(cursor, hi)
        }
        if dur > cursor + 1e-9 {
            visible.append(cursor ..< dur)
        }
        return visible
    }

    /// Inverse of `span`: map a collapsed (post-cut) `[begin, end)` span back onto
    /// the master timeline, skipping over `cuts`. A span straddling one or more cut
    /// boundaries splits into one piece per visible range it touches; portions
    /// outside `[0, remainingDuration)` are dropped. Returns `[]` for empty/invalid
    /// spans (`end <= begin`) or when nothing is visible.
    static func unmapSpan(begin: Double, end: Double,
                          cuts: [Range<Double>],
                          duration: Double) -> [(begin: Double, end: Double)] {
        guard end > begin else { return [] }
        var out: [(begin: Double, end: Double)] = []
        var collapsedCursor = 0.0
        for seg in visibleRanges(duration: duration, cuts: cuts) {
            let segLen = seg.upperBound - seg.lowerBound
            let cStart = collapsedCursor
            let cEnd = collapsedCursor + segLen
            collapsedCursor = cEnd
            let lo = max(begin, cStart)
            let hi = min(end, cEnd)
            if hi - lo > 1e-9 {
                out.append((seg.lowerBound + (lo - cStart),
                            seg.lowerBound + (hi - cStart)))
            }
        }
        return out
    }
}
