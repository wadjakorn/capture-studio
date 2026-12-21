import Foundation

/// Pure cue math for the subtitle track: which cues are visible at a time, lane
/// sub-row packing, and clamping/dropping cues against the clip duration. No
/// AVFoundation, no UI — all unit-tested. Cues are read-only (SRT-driven), so
/// unlike `TextTimeline` there are no move/add/remove operations.
enum SubtitleTimeline {
    /// Every cue live at `t`. Span is half-open `[begin, end)`.
    static func active(at t: Double, cues: [SubtitleCue]) -> [SubtitleCue] {
        cues.filter { $0.begin <= t && t < $0.end }
    }

    /// Shift every cue by `offset` seconds, then drop cues that fall entirely
    /// outside `[0, duration)` and clamp the survivors to that range. Preserves
    /// order. `offset == 0` reproduces the previous `clamped` behavior.
    static func effective(_ cues: [SubtitleCue], offset: Double, duration: Double) -> [SubtitleCue] {
        cues.compactMap { cue in
            let begin = cue.begin + offset
            let end = cue.end + offset
            guard end > 0, begin < duration else { return nil }
            var c = cue
            c.begin = max(0, begin)
            c.end = min(end, duration)
            return c
        }
    }

    /// Map cues whose timestamps are in collapsed (post-cut) time — e.g. an `.srt`
    /// generated from the trimmed/cut export — onto the master timeline by skipping
    /// `cuts`. When `cuts` is empty, returns `cues` unchanged (preserving cues past
    /// `duration` so a negative offset can still pull them in). A cue straddling a
    /// cut boundary splits across the adjacent visible segments (first piece keeps
    /// the original `id`; subsequent pieces get fresh UUIDs).
    static func unmap(_ cues: [SubtitleCue], cuts: [Range<Double>],
                      duration: Double) -> [SubtitleCue] {
        guard !cuts.isEmpty else { return cues }
        return cues.flatMap { cue -> [SubtitleCue] in
            let pieces = TimelineCut.unmapSpan(begin: cue.begin, end: cue.end,
                                               cuts: cuts, duration: duration)
            return pieces.enumerated().map { index, span in
                SubtitleCue(id: index == 0 ? cue.id : UUID(),
                            begin: span.begin, end: span.end, text: cue.text)
            }
        }
    }

    /// Greedy interval packing for the lane: cues sorted by `begin`, each placed
    /// in the first sub-row whose last cue ends at or before this cue's begin.
    /// Display-only.
    static func subRows(_ cues: [SubtitleCue]) -> [[SubtitleCue]] {
        let sorted = cues.sorted { $0.begin < $1.begin }
        var rows: [[SubtitleCue]] = []
        for cue in sorted {
            if let i = rows.firstIndex(where: { ($0.last?.end ?? -.infinity) <= cue.begin }) {
                rows[i].append(cue)
            } else {
                rows.append([cue])
            }
        }
        return rows
    }
}
